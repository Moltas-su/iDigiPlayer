import SwiftUI
import AppKit
import ImageIO
import Combine
import QuartzCore

/// Manages saved Navidrome / OpenSubsonic server configuration, catalog browsing,
/// search, album track fetching, and lazy cover art loading.
@MainActor
public final class NavidromeServerManager: ObservableObject {
    private var playingAlbumID: String?
    private var archiveLoadIDs: Set<String> = []
    private var catalogGeneration = UUID()
    private var albumsByID: [String: DigitalAlbum] = [:]
    private var hydratedAlbums: [String: DigitalAlbum] = [:]

    private func trimImageCacheIfNeeded<K>(_ dict: inout [K: NSImage], limit: Int) {
        while dict.count > limit, let key = dict.keys.first { dict.removeValue(forKey: key) }
    }

    private func trimArtworkCaches() {
        if albumFrontCovers.count > 120 { trimImageCacheIfNeeded(&albumFrontCovers, limit: 120) }
        if albumDiscImages.keys.contains(where: { $0 != selectedAlbum?.id && $0 != playingAlbumID }) {
            albumDiscImages = albumDiscImages.filter { $0.key == selectedAlbum?.id || $0.key == playingAlbumID }
        }
        if albumBackdrops.keys.contains(where: { $0 != selectedAlbum?.id && $0 != playingAlbumID }) {
            albumBackdrops = albumBackdrops.filter { $0.key == selectedAlbum?.id || $0.key == playingAlbumID }
        }
        if albumDiscImages.count > 4 { trimImageCacheIfNeeded(&albumDiscImages, limit: 4) }
        if albumBackdrops.count > 4 { trimImageCacheIfNeeded(&albumBackdrops, limit: 4) }
        if coverArtImages.count > 120 { trimImageCacheIfNeeded(&coverArtImages, limit: 120) }
    }

    public func thumbnailCacheKey(albumID: String?, coverArtID: String?) -> String {
        "\(serverConfig?.id.uuidString ?? "unconfigured")|\(albumID ?? "")|\(coverArtID ?? "")"
    }

    public func thumbnailImage(albumID: String?, coverArtID: String?, reload: Bool = false) async -> NSImage? {
        let key = thumbnailCacheKey(albumID: albumID, coverArtID: coverArtID)
        if !reload, let cached = ThumbnailImageCache.shared.image(for: key) { return cached }
        let generation = catalogGeneration
        let allowDiskCache = shouldCacheMetadataToDisk
        let isNavidromeMode = (metadataSource == .navidrome)
        let album = albumID.flatMap { id in
            albumsByID[id] ?? (selectedAlbum?.id == id ? selectedAlbum : nil)
                ?? serverConfig.map { DigitalAlbum(id: id, title: "", artist: "", trackCount: 0,
                    duration: 0, coverArtID: coverArtID, source: .navidrome(serverID: $0.id), tracks: []) }
        }
        if allowDiskCache, let album {
            let store = archiveStore
            let cg = await decodeThumbnail {
                store.loadDigitalAlbumFrontCover(for: album, maxPixelSize: 300, requireOriginalSource: isNavidromeMode)
            }
            guard !Task.isCancelled, generation == catalogGeneration else { return nil }
            if let cg {
                let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                ThumbnailImageCache.shared.store(image, for: key)
                return image
            }
        }
        guard !Task.isCancelled, let coverArtID, let client,
              let data = try? await client.fetchCoverArtData(coverArtID: coverArtID, size: 300, cacheToDisk: allowDiskCache) else { return nil }
        let cg = await decodeThumbnail {
            MetadataArchiveStore.loadThumbnail(from: data, maxPixelSize: 300)
        }
        guard !Task.isCancelled, generation == catalogGeneration, let cg else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        ThumbnailImageCache.shared.store(image, for: key)
        if allowDiskCache, let album {
            let store = archiveStore
            Task.detached(priority: .userInitiated) {
                store.saveFallbackCoverImage(
                    cg,
                    for: album,
                    backdropCG: nil,
                    overwrite: isNavidromeMode,
                    archivedAsNavidromeOriginal: isNavidromeMode
                )
            }
        }
        return image
    }

    public func loadArchivedFrontCoverIfNeeded(for albumID: String, size: Int = 256) {
        guard albumFrontCovers[albumID] == nil, archiveLoadIDs.insert(albumID).inserted else { return }
        Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            defer { self.archiveLoadIDs.remove(albumID) }
            let coverID = self.albumsByID[albumID]?.coverArtID ?? self.selectedAlbum?.coverArtID
            if let image = await self.thumbnailImage(albumID: albumID, coverArtID: coverID) {
                self.albumFrontCovers[albumID] = MetadataArchiveStore.thumbnailImage(image)
                self.trimArtworkCaches()
            }
        }
    }

    private static let configDefaultsKey = "com.iDigiPlayer.navidrome.serverConfig"

    @Published public private(set) var serverConfig: NavidromeServerConfig?
    @Published public private(set) var isConnected: Bool = false
    @Published public private(set) var isConnecting: Bool = false
    @Published public private(set) var isLoadingCatalog: Bool = false
    @Published public private(set) var isLoadingAlbum: Bool = false
    @Published public private(set) var isSearching: Bool = false
    @Published public private(set) var serverStatusMessage: String = "Not configured"
    @Published public private(set) var errorMessage: String?

    @Published public private(set) var albums: [DigitalAlbum] = [] {
        didSet {
            albumsByID = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            hydratedAlbums.removeAll()
        }
    }

    public func album(withID id: String) -> DigitalAlbum? { albumsByID[id] }

    public func cachedOrSummaryAlbum(for summary: DigitalAlbum) -> DigitalAlbum {
        if let cached = hydratedAlbums[summary.id] { return cached }
        guard shouldCacheMetadataToDisk else { return summary }
        let hydrated = archiveStore.loadDigitalAlbumTracksOnly(
            for: summary,
            requireOriginalSource: metadataSource == .navidrome
        ) ?? summary
        if !hydrated.tracks.isEmpty { hydratedAlbums[summary.id] = hydrated }
        return hydrated
    }

    private func finishAlbumLoading(_ album: DigitalAlbum) {
        hydratedAlbums[album.id] = album
        if selectedAlbum != album { selectedAlbum = album }
        if isLoadingAlbum { isLoadingAlbum = false }
    }
    @Published public private(set) var artists: [DigitalArtist] = []
    @Published public var selectedAlbum: DigitalAlbum?
    @Published public private(set) var searchResults: (artists: [DigitalArtist], albums: [DigitalAlbum], tracks: [DigitalTrack])?
    @Published public private(set) var coverArtImages: [String: NSImage] = [:]
    @Published public private(set) var albumFrontCovers: [String: NSImage] = [:]
    @Published public private(set) var albumDiscImages: [String: NSImage] = [:]
    @Published public private(set) var albumBackdrops: [String: NSImage] = [:]
    @Published public private(set) var coverRevisionByAlbumID: [String: Int] = [:]
    @Published public private(set) var enrichedAlbumIDs: Set<String> = []
    @Published public private(set) var trackStatsByID: [String: NavidromeMediaStats] = [:]
    @Published public private(set) var albumStatsByID: [String: NavidromeMediaStats] = [:]
    @Published public private(set) var allSyncedTracks: [DigitalTrack] = []
    @Published public private(set) var lastStatsSyncDate: Date?
    @Published public private(set) var isSyncingStats: Bool = false

    @Published public var metadataSource: NavidromeMetadataSource {
        didSet {
            guard oldValue != metadataSource else { return }
            defaults.set(metadataSource.rawValue, forKey: NavidromeMetadataDefaults.metadataSourceKey)
            handleMetadataSourceChanged()
        }
    }

    @Published public var downloadDiscArtworkInNavidromeMode: Bool {
        didSet {
            guard oldValue != downloadDiscArtworkInNavidromeMode else { return }
            defaults.set(downloadDiscArtworkInNavidromeMode, forKey: NavidromeMetadataDefaults.downloadDiscArtworkKey)
            handleDiscArtworkSettingChanged()
        }
    }

    @Published public var cacheNavidromeMetadataToDisk: Bool {
        didSet {
            guard oldValue != cacheNavidromeMetadataToDisk else { return }
            defaults.set(cacheNavidromeMetadataToDisk, forKey: NavidromeMetadataDefaults.cacheMetadataToDiskKey)
        }
    }

    public var shouldCacheMetadataToDisk: Bool {
        metadataSource == .musicBrainz || cacheNavidromeMetadataToDisk
    }

    public var onAlbumEnriched: ((DigitalAlbum) -> Void)?
    public var onStatsUpdated: (([String: NavidromeMediaStats]) -> Void)?
    public var onRatingUpdated: ((String, Int, Bool) -> Void)?

    public let offlineDownloads: OfflineDownloadManager
    private let archiveStore: MetadataArchiveStore
    private let artworkService: CDOnlineArtworkService
    private let defaults: UserDefaults
    private var client: NavidromeClient?
    private var metadataSourceChangeTask: Task<Void, Never>?
    private var inFlightArtIDs: Set<String> = []
    private var inFlightEnrichmentIDs: Set<String> = []
    private var inFlightStatsAlbumIDs: Set<String> = []
    private var inMemoryDiscImages: [String: NSImage] = [:]
    private var inMemoryDiscLookupAttemptedIDs: Set<String> = []
    private var searchTask: Task<Void, Never>?
    private var periodicStatsTask: Task<Void, Never>?
    private var statsSyncObserver: NSObjectProtocol?
    private var lastAutoStatsSyncAt: Date = .distantPast

    public init(
        archiveStore: MetadataArchiveStore = .shared,
        artworkService: CDOnlineArtworkService? = nil,
        offlineDownloads: OfflineDownloadManager? = nil,
        loadSavedConfiguration: Bool = true,
        userDefaults: UserDefaults = .standard
    ) {
        self.archiveStore = archiveStore
        self.artworkService = artworkService ?? (archiveStore === MetadataArchiveStore.shared ? .shared : CDOnlineArtworkService(archiveStore: archiveStore))
        self.offlineDownloads = offlineDownloads ?? .shared
        self.defaults = userDefaults

        if let rawSource = userDefaults.string(forKey: NavidromeMetadataDefaults.metadataSourceKey),
           let parsedSource = NavidromeMetadataSource(rawValue: rawSource) {
            self.metadataSource = parsedSource
        } else {
            self.metadataSource = .navidrome
        }
        if userDefaults.object(forKey: NavidromeMetadataDefaults.downloadDiscArtworkKey) == nil {
            self.downloadDiscArtworkInNavidromeMode = false
        } else {
            self.downloadDiscArtworkInNavidromeMode = userDefaults.bool(forKey: NavidromeMetadataDefaults.downloadDiscArtworkKey)
        }
        if userDefaults.object(forKey: NavidromeMetadataDefaults.cacheMetadataToDiskKey) == nil {
            self.cacheNavidromeMetadataToDisk = true
        } else {
            self.cacheNavidromeMetadataToDisk = userDefaults.bool(forKey: NavidromeMetadataDefaults.cacheMetadataToDiskKey)
        }

        if loadSavedConfiguration {
            loadSavedConfig()
        }
        setupLifecycleSync()
    }

    isolated deinit {
        periodicStatsTask?.cancel()
        if let observer = statsSyncObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func setupLifecycleSync() {
        statsSyncObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isConnected, !self.isSyncingStats else { return }
                if Date().timeIntervalSince(self.lastAutoStatsSyncAt) >= 12 {
                    self.lastAutoStatsSyncAt = Date()
                    await self.syncLibraryStats(showProgress: false)
                }
            }
        }
    }

    internal func configureForTesting(config: NavidromeServerConfig, client: NavidromeClient, albums: [DigitalAlbum]) {
        self.serverConfig = config
        self.client = client
        self.isConnected = true
        self.albums = albums
        self.archiveStore.registerServerConfig(config)
    }

    public var activeClient: NavidromeClient? { client }

    public func registerIfConfigured(on engine: DigitalAudioPlayerEngine) {
        wireEngineCallbacks(on: engine)
        guard let config = serverConfig else { return }
        if client == nil {
            client = NavidromeClient(config: config)
        }
        if let client {
            engine.registerNavidromeClient(client, forServerID: config.id)
        }
    }

    private func wireEngineCallbacks(on engine: DigitalAudioPlayerEngine) {
        engine.offlineDownloads = offlineDownloads
        onAlbumEnriched = { [weak engine] enriched in
            engine?.applyEnrichedAlbumMetadata(enriched)
        }
        onStatsUpdated = { [weak engine] stats in
            engine?.applyMediaStats(trackStats: stats)
        }
        onRatingUpdated = { [weak engine] id, rating, isAlbum in
            engine?.applyRatingUpdate(id: id, rating: rating, isAlbum: isAlbum)
        }
        engine.onTrackScrobbled = { [weak self] track in
            self?.recordLocalScrobble(for: track)
        }
    }

    public func reconnectIfSaved(engine: DigitalAudioPlayerEngine) async {
        guard let config = serverConfig, !isConnected, !isConnecting else { return }
        guard NavidromeCredentialStore.loadPassword(forServerID: config.id) != nil else {
            serverStatusMessage = "Password required"
            return
        }
        await connectAndRefresh(config: config, password: nil, engine: engine)
    }

    public func connectAndSave(
        name: String,
        baseURLString: String,
        username: String,
        password: String,
        streamFormat: NavidromeStreamFormat,
        maxBitRateKbps: Int,
        engine: DigitalAudioPlayerEngine
    ) async {
        let trimmedURL = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedURLString: String
        if trimmedURL.hasPrefix("http://") || trimmedURL.hasPrefix("https://") {
            normalizedURLString = trimmedURL
        } else {
            normalizedURLString = "https://\(trimmedURL)"
        }

        guard let parsedURL = URL(string: normalizedURLString),
              let scheme = parsedURL.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              parsedURL.host != nil
        else {
            errorMessage = "Please enter a valid http:// or https:// server URL."
            return
        }

        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUser.isEmpty else {
            errorMessage = "Username is required."
            return
        }

        let serverID = serverConfig?.id ?? UUID()
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (parsedURL.host ?? "Navidrome")
            : name.trimmingCharacters(in: .whitespacesAndNewlines)

        let effectivePassword: String?
        if !password.isEmpty {
            NavidromeCredentialStore.savePassword(password, forServerID: serverID)
            effectivePassword = password
        } else {
            effectivePassword = NavidromeCredentialStore.loadPassword(forServerID: serverID)
        }

        guard let resolvedPass = effectivePassword, !resolvedPass.isEmpty else {
            errorMessage = "Password is required."
            return
        }

        let newConfig = NavidromeServerConfig(
            id: serverID,
            name: cleanName,
            baseURL: parsedURL,
            username: cleanUser,
            streamFormat: streamFormat,
            maxBitRateKbps: maxBitRateKbps
        )

        saveConfig(newConfig)
        await connectAndRefresh(config: newConfig, password: resolvedPass, engine: engine)
    }

    private func handleMetadataSourceChanged() {
        inFlightEnrichmentIDs.removeAll()
        hydratedAlbums.removeAll()
        enrichedAlbumIDs.removeAll()
        inMemoryDiscImages.removeAll()
        inMemoryDiscLookupAttemptedIDs.removeAll()
        for alb in albums {
            ThumbnailImageCache.shared.removeImage(for: thumbnailCacheKey(albumID: alb.id, coverArtID: alb.coverArtID))
            coverRevisionByAlbumID[alb.id, default: 0] += 1
        }
        albumFrontCovers.removeAll()
        albumDiscImages.removeAll()
        albumBackdrops.removeAll()
        coverArtImages.removeAll()

        let previouslySelected = selectedAlbum
        let previouslyPlayingID = playingAlbumID
        metadataSourceChangeTask?.cancel()
        if serverConfig != nil, isConnected {
            metadataSourceChangeTask = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                await self.refreshCatalog()
                guard !Task.isCancelled else { return }
                if let previouslySelected,
                   self.selectedAlbum == nil || self.selectedAlbum?.id == previouslySelected.id,
                   let updatedSummary = self.albumsByID[previouslySelected.id] {
                    await self.loadAlbumDetails(updatedSummary)
                }
                guard !Task.isCancelled else { return }
                if let previouslyPlayingID, previouslyPlayingID != self.selectedAlbum?.id {
                    await self.enrichAlbumIfNeeded(albumID: previouslyPlayingID)
                }
            }
        } else if let config = serverConfig, shouldCacheMetadataToDisk {
            restoreArchivedLibrary(for: config)
        }
    }

    private func handleDiscArtworkSettingChanged() {
        guard metadataSource == .navidrome else { return }
        if !downloadDiscArtworkInNavidromeMode {
            albumDiscImages.removeAll()
            inMemoryDiscImages.removeAll()
        } else {
            if let selected = selectedAlbum {
                Task { [weak self] in
                    await self?.loadAlbumDetails(selected)
                }
            }
            if let playingID = playingAlbumID, playingID != selectedAlbum?.id {
                Task { [weak self] in
                    await self?.enrichAlbumIfNeeded(albumID: playingID)
                }
            }
        }
    }

    /// Removes cached Navidrome catalog/stats snapshots, album metadata/artwork subfolders,
    /// and cached cover art images from local disk without affecting Local/SMB or Audio CD archives.
    public func clearNavidromeDiskCache() {
        let store = archiveStore
        let config = serverConfig
        let activeClient = client
        Task.detached(priority: .userInitiated) {
            store.clearNavidromeDiskCache(for: config)
            await activeClient?.clearDiskArtCache()
        }
    }

    private func connectAndRefresh(
        config: NavidromeServerConfig,
        password: String?,
        engine: DigitalAudioPlayerEngine
    ) async {
        restoreArchivedLibrary(for: config)

        isConnecting = true
        errorMessage = nil
        serverStatusMessage = "Connecting to \(config.name)…"

        let activeClient: NavidromeClient
        if let existing = client {
            await existing.updateConfig(config, passwordOverride: password)
            activeClient = existing
        } else {
            activeClient = NavidromeClient(config: config, passwordOverride: password)
            client = activeClient
        }
        engine.registerNavidromeClient(activeClient, forServerID: config.id)
        wireEngineCallbacks(on: engine)

        do {
            let pingInfo = try await activeClient.ping()
            isConnected = true
            let apiTag = pingInfo.isOpenSubsonic ? "OpenSubsonic" : "Subsonic"
            serverStatusMessage = "\(config.name) · \(apiTag) \(pingInfo.serverVersion)"
            isConnecting = false
            startPeriodicStatsSync()
            await refreshCatalog()
        } catch {
            isConnected = false
            isConnecting = false
            serverStatusMessage = "Connection failed"
            errorMessage = error.localizedDescription
        }
    }

    public func refreshCatalog() async {
        guard let client, let config = serverConfig else { return }
        inFlightEnrichmentIDs.removeAll()
        hydratedAlbums.removeAll()
        catalogGeneration = UUID()
        let generation = catalogGeneration
        archiveLoadIDs.removeAll()
        isLoadingCatalog = true
        errorMessage = nil
        do {
            async let fetchedAlbums = client.fetchEntireAlbumCatalog()
            async let fetchedArtists = client.getArtists()
            let (albumList, artistList) = try await (fetchedAlbums, fetchedArtists)

            let store = archiveStore
            let allowDiskCache = shouldCacheMetadataToDisk
            let preserveOriginal = (metadataSource == .navidrome)
            let resolvedAlbums = await Task.detached(priority: .userInitiated) {
                if allowDiskCache {
                    store.registerServerConfig(config)
                    let summaries = albumList.map { store.hydrateMetadataOnly($0, preserveOriginalMetadata: preserveOriginal) }
                    store.saveCatalogSnapshot(albums: summaries, artists: artistList, for: config)
                    return summaries
                } else {
                    return albumList
                }
            }.value
            guard self.serverConfig?.id == config.id, self.catalogGeneration == generation else { return }
            for album in resolvedAlbums {
                albumStatsByID[album.id] = NavidromeMediaStats(
                    playCount: album.playCount,
                    lastPlayed: album.lastPlayed,
                    userRating: album.userRating,
                    isStarred: album.isStarred
                )
            }
            self.albums = resolvedAlbums
            self.artists = artistList

            Task(priority: .utility) { [weak self] in
                await self?.syncLibraryStats(showProgress: false)
            }

        } catch {
            guard self.catalogGeneration == generation else { return }
            self.errorMessage = error.localizedDescription
        }
        isLoadingCatalog = false
    }

    public func loadAlbumDetails(_ summary: DigitalAlbum) async {
        guard let config = serverConfig else { return }
        let generation = catalogGeneration
        let allowDiskCache = shouldCacheMetadataToDisk
        let isNavidromeMode = (metadataSource == .navidrome)
        let includeDiscArt = !isNavidromeMode || downloadDiscArtworkInNavidromeMode

        let initial = cachedOrSummaryAlbum(for: summary)
        if selectedAlbum != initial { selectedAlbum = initial }
        trimArtworkCaches()
        if initial.tracks.isEmpty && !isLoadingAlbum { isLoadingAlbum = true }

        let store = archiveStore
        let bundle: MetadataArchiveStore.LoadedDigitalAlbumBundle?
        if allowDiskCache {
            bundle = await Task.detached(priority: .userInitiated) {
                store.registerServerConfig(config)
                return store.loadDigitalAlbum(for: summary, thumbnailFrontCover: true)
            }.value
            guard !Task.isCancelled, catalogGeneration == generation, serverConfig?.id == config.id, selectedAlbum?.id == summary.id else { return }
        } else {
            bundle = nil
        }

        if let bundle {
            let isBundleValidForCurrentMode: Bool
            if isNavidromeMode {
                isBundleValidForCurrentMode = bundle.info.hasCompleteSongs && bundle.info.isOriginalSourceArchive
            } else {
                isBundleValidForCurrentMode = bundle.info.hasCompleteSongs
                    && (bundle.info.useOriginalSourceMetadata == true
                        || (bundle.info.coverLookupDone && bundle.info.archivedAsNavidromeOriginal != true))
            }
            if isBundleValidForCurrentMode {
                let baseSummary = albumsByID[summary.id] ?? summary
                let hydrated = applyingLiveStats(
                    to: hydrateAlbum(
                        baseSummary,
                        from: bundle,
                        serverID: config.id,
                        preserveOriginalMetadata: isNavidromeMode || bundle.info.useOriginalSourceMetadata == true,
                        includeDiscArtwork: includeDiscArt && bundle.info.useOriginalSourceMetadata != true
                    )
                )
                finishAlbumLoading(hydrated)
                if client != nil && isConnected {
                    Task(priority: .utility) { [weak self] in
                        await self?.refreshAlbumStats(albumID: summary.id)
                    }
                }
                if isNavidromeMode && downloadDiscArtworkInNavidromeMode && bundle.info.discLookupDone != true && bundle.discCG == nil {
                    await resolveNavidromeDiscArtworkIfNeeded(
                        for: hydrated,
                        frontCG: bundle.frontCoverCG,
                        backdropCG: bundle.backdropCG
                    )
                }
                return
            }
        }

        guard let client else { isLoadingAlbum = false; return }
        if initial.tracks.isEmpty && !isLoadingAlbum { isLoadingAlbum = true }
        errorMessage = nil
        do {
            // Fetch all songs from Navidrome first so both track playback and MusicBrainz
            // matching have the complete tracklist.
            let detailed = applyingLiveStats(to: try await client.getAlbum(id: summary.id, enrichWithMusicBrainz: false))

            if isNavidromeMode || bundle?.info.useOriginalSourceMetadata == true {
                finishAlbumLoading(detailed)
                let (frontCG, backdropCG) = await fetchAndApplyNavidromeCover(
                    for: detailed,
                    cacheToDisk: allowDiskCache,
                    fallbackFrontCG: bundle?.info.isOriginalSourceArchive == true ? bundle?.frontCoverCG : nil,
                    fallbackBackdropCG: bundle?.info.isOriginalSourceArchive == true ? bundle?.backdropCG : nil,
                    isForSelectionOrPlayback: { [weak self] in
                        self?.selectedAlbum?.id == summary.id || self?.playingAlbumID == summary.id
                    }
                )
                guard !Task.isCancelled, catalogGeneration == generation, serverConfig?.id == config.id else { return }

                let keepPerAlbumOriginal = !isNavidromeMode && bundle?.info.useOriginalSourceMetadata == true
                if !isNavidromeMode || !downloadDiscArtworkInNavidromeMode {
                    albumDiscImages.removeValue(forKey: detailed.id)
                    if allowDiskCache {
                        await Task.detached(priority: .userInitiated) {
                            _ = store.saveDigitalAlbum(
                                detailed,
                                resolvedTracks: [],
                                releaseID: detailed.musicBrainzID,
                                releaseGroupID: nil,
                                candidateReleaseIDs: nil,
                                coverLookupDone: true,
                                frontCoverCG: frontCG,
                                discCG: nil,
                                backdropCG: backdropCG,
                                clearExistingDiscIfNil: true,
                                clearExistingCoverIfNil: frontCG == nil,
                                clearExistingResolvedTracks: true,
                                useOriginalSourceMetadata: keepPerAlbumOriginal,
                                discLookupDone: false,
                                archivedAsNavidromeOriginal: isNavidromeMode
                            )
                        }.value
                    }
                } else {
                    if allowDiskCache {
                        await Task.detached(priority: .userInitiated) {
                            _ = store.saveDigitalAlbum(
                                detailed,
                                resolvedTracks: [],
                                releaseID: detailed.musicBrainzID,
                                releaseGroupID: nil,
                                candidateReleaseIDs: nil,
                                coverLookupDone: true,
                                frontCoverCG: frontCG,
                                discCG: bundle?.discCG,
                                backdropCG: backdropCG,
                                clearExistingCoverIfNil: frontCG == nil,
                                clearExistingResolvedTracks: true,
                                useOriginalSourceMetadata: false,
                                discLookupDone: bundle?.info.discLookupDone ?? false,
                                archivedAsNavidromeOriginal: true
                            )
                        }.value
                    }
                    guard !Task.isCancelled, catalogGeneration == generation, serverConfig?.id == config.id else { return }
                    await resolveNavidromeDiscArtworkIfNeeded(
                        for: detailed,
                        frontCG: frontCG,
                        backdropCG: backdropCG
                    )
                }
                return
            }

            let service = artworkService
            let cachedMB = await Task.detached(priority: .userInitiated) {
                service.cachedMetadataAndArtwork(for: detailed)
            }.value
            guard !Task.isCancelled, catalogGeneration == generation, serverConfig?.id == config.id, selectedAlbum?.id == summary.id else { return }
            if let cachedMB {
                let enriched = applyMusicBrainzResult(cachedMB, onto: detailed)
                finishAlbumLoading(enriched)
                return
            }

            finishAlbumLoading(detailed)

            await resolveMusicBrainzEnrichment(for: detailed)
        } catch {
            guard !Task.isCancelled, catalogGeneration == generation, serverConfig?.id == config.id, selectedAlbum?.id == summary.id else { return }
            errorMessage = error.localizedDescription
            isLoadingAlbum = false
        }
    }

    /// Resolves full tracks for a Navidrome album summary (used when adding an album to a playlist).
    public func resolveTracks(for summary: DigitalAlbum) async -> [DigitalTrack] {
        if !summary.tracks.isEmpty { return summary.tracks }
        if shouldCacheMetadataToDisk, let config = serverConfig {
            let store = archiveStore
            let isNavidromeMode = (metadataSource == .navidrome)
            let bundle = await Task.detached(priority: .userInitiated) {
                store.registerServerConfig(config)
                return store.loadDigitalAlbum(for: summary, thumbnailFrontCover: false)
            }.value
            if let bundle, bundle.info.hasCompleteSongs,
               (!isNavidromeMode || bundle.info.isOriginalSourceArchive) {
                return hydrateAlbum(
                    summary,
                    from: bundle,
                    serverID: config.id,
                    preserveOriginalMetadata: isNavidromeMode || bundle.info.useOriginalSourceMetadata == true,
                    includeDiscArtwork: !isNavidromeMode || downloadDiscArtworkInNavidromeMode
                ).tracks
            }
        }
        guard let client,
              let detailed = try? await client.getAlbum(id: summary.id, enrichWithMusicBrainz: false)
        else {
            return []
        }
        return detailed.tracks
    }

    /// Ensures a Navidrome album (such as the currently playing queue item) receives full
    /// MusicBrainz metadata, CD disc art, front cover, and ambient background if not yet enriched.
    public func enrichAlbumIfNeeded(albumID: String) async {
        playingAlbumID = albumID
        trimArtworkCaches()
        guard !albumID.isEmpty, !inFlightEnrichmentIDs.contains(albumID) else { return }

        let allowDiskCache = shouldCacheMetadataToDisk
        let isNavidromeMode = (metadataSource == .navidrome)
        let includeDiscArt = !isNavidromeMode || downloadDiscArtworkInNavidromeMode

        if allowDiskCache, let summary = albumsByID[albumID], let config = serverConfig {
            let store = archiveStore
            let bundle = await Task.detached(priority: .userInitiated) {
                store.loadDigitalAlbum(for: summary, thumbnailFrontCover: true)
            }.value
            guard playingAlbumID == albumID, serverConfig?.id == config.id else { return }
            if let bundle {
                let isBundleValidForCurrentMode: Bool
                if isNavidromeMode {
                    isBundleValidForCurrentMode = bundle.info.hasCompleteSongs && bundle.info.isOriginalSourceArchive
                } else {
                    isBundleValidForCurrentMode = bundle.info.hasCompleteSongs
                        && (bundle.info.useOriginalSourceMetadata == true
                            || (bundle.info.coverLookupDone && bundle.info.archivedAsNavidromeOriginal != true))
                }
                if isBundleValidForCurrentMode {
                    let hydrated = applyingLiveStats(
                        to: hydrateAlbum(
                            summary,
                            from: bundle,
                            serverID: config.id,
                            preserveOriginalMetadata: isNavidromeMode || bundle.info.useOriginalSourceMetadata == true,
                            includeDiscArtwork: includeDiscArt && bundle.info.useOriginalSourceMetadata != true
                        )
                    )
                    onAlbumEnriched?(hydrated)
                    if isNavidromeMode && downloadDiscArtworkInNavidromeMode && bundle.info.discLookupDone != true && bundle.discCG == nil {
                        await resolveNavidromeDiscArtworkIfNeeded(
                            for: hydrated,
                            frontCG: bundle.frontCoverCG,
                            backdropCG: bundle.backdropCG
                        )
                    }
                    return
                }
            }
        }
        guard let client else { return }
        let generation = catalogGeneration
        let revision = coverRevisionByAlbumID[albumID, default: 0]

        if isNavidromeMode {
            guard let fullAlbum = try? await client.getAlbum(id: albumID, enrichWithMusicBrainz: false) else {
                return
            }
            guard catalogGeneration == generation,
                  playingAlbumID == albumID,
                  coverRevisionByAlbumID[albumID, default: 0] == revision else { return }
            let detailedWithStats = applyingLiveStats(to: fullAlbum)
            onAlbumEnriched?(detailedWithStats)

            let (frontCG, backdropCG) = await fetchAndApplyNavidromeCover(
                for: detailedWithStats,
                cacheToDisk: allowDiskCache,
                fallbackFrontCG: nil,
                fallbackBackdropCG: nil,
                isForSelectionOrPlayback: { [weak self] in
                    self?.selectedAlbum?.id == albumID || self?.playingAlbumID == albumID
                }
            )
            guard catalogGeneration == generation,
                  playingAlbumID == albumID,
                  coverRevisionByAlbumID[albumID, default: 0] == revision else { return }

            if allowDiskCache {
                let store = archiveStore
                let clearDisc = !downloadDiscArtworkInNavidromeMode
                await Task.detached(priority: .userInitiated) {
                    _ = store.saveDigitalAlbum(
                        detailedWithStats,
                        resolvedTracks: [],
                        releaseID: detailedWithStats.musicBrainzID,
                        releaseGroupID: nil,
                        candidateReleaseIDs: nil,
                        coverLookupDone: true,
                        frontCoverCG: frontCG,
                        discCG: nil,
                        backdropCG: backdropCG,
                        clearExistingDiscIfNil: clearDisc,
                        clearExistingCoverIfNil: frontCG == nil,
                        clearExistingResolvedTracks: true,
                        useOriginalSourceMetadata: false,
                        discLookupDone: false,
                        archivedAsNavidromeOriginal: true
                    )
                }.value
            }

            if downloadDiscArtworkInNavidromeMode {
                await resolveNavidromeDiscArtworkIfNeeded(
                    for: detailedWithStats,
                    frontCG: frontCG,
                    backdropCG: backdropCG
                )
            } else {
                albumDiscImages.removeValue(forKey: albumID)
            }
            return
        }

        inFlightEnrichmentIDs.insert(albumID)
        defer { inFlightEnrichmentIDs.remove(albumID) }

        guard let fullAlbum = try? await client.getAlbum(id: albumID, enrichWithMusicBrainz: false) else {
            return
        }
        let mbResult = await artworkService.resolveMetadataAndArtwork(for: fullAlbum)
        guard catalogGeneration == generation,
              playingAlbumID == albumID,
              coverRevisionByAlbumID[albumID, default: 0] == revision else { return }
        _ = applyMusicBrainzResult(mbResult, onto: fullAlbum)
    }

    private func fetchAndApplyNavidromeCover(
        for album: DigitalAlbum,
        cacheToDisk: Bool,
        fallbackFrontCG: CGImage?,
        fallbackBackdropCG: CGImage?,
        isForSelectionOrPlayback: () -> Bool
    ) async -> (frontCG: CGImage?, backdropCG: CGImage?) {
        let generation = catalogGeneration
        var coverData: Data?
        if let coverArtID = album.coverArtID, let client {
            coverData = try? await client.fetchCoverArtData(coverArtID: coverArtID, size: 600, cacheToDisk: cacheToDisk)
        }
        guard !Task.isCancelled, catalogGeneration == generation else { return (fallbackFrontCG, fallbackBackdropCG) }

        let (frontCG, backdropCG) = await Task.detached(priority: .userInitiated) { () -> (CGImage?, CGImage?) in
            let front = coverData.flatMap { MetadataArchiveStore.loadThumbnail(from: $0, maxPixelSize: 1200) } ?? fallbackFrontCG
            let backdrop = front.flatMap { DiscImageAligner.renderBlurredAmbientBackdrop(from: $0) } ?? fallbackBackdropCG
            return (front, backdrop)
        }.value
        guard !Task.isCancelled, catalogGeneration == generation else { return (frontCG, backdropCG) }

        let thumbKey = thumbnailCacheKey(albumID: album.id, coverArtID: album.coverArtID)
        if let frontCG {
            let fullFront = NSImage(cgImage: frontCG, size: NSSize(width: frontCG.width, height: frontCG.height))
            let thumb = MetadataArchiveStore.thumbnailImage(fullFront) ?? fullFront
            albumFrontCovers[album.id] = thumb
            ThumbnailImageCache.shared.store(thumb, for: thumbKey)
        }
        if let backdropCG, isForSelectionOrPlayback() {
            albumBackdrops[album.id] = NSImage(cgImage: backdropCG, size: NSSize(width: backdropCG.width, height: backdropCG.height))
        }
        trimArtworkCaches()
        return (frontCG, backdropCG)
    }

    private func resolveNavidromeDiscArtworkIfNeeded(
        for album: DigitalAlbum,
        frontCG: CGImage?,
        backdropCG: CGImage?
    ) async {
        guard metadataSource == .navidrome, downloadDiscArtworkInNavidromeMode else { return }
        let saveToArchive = shouldCacheMetadataToDisk

        if !saveToArchive, inMemoryDiscLookupAttemptedIDs.contains(album.id) {
            if let cachedDisc = inMemoryDiscImages[album.id],
               album.id == selectedAlbum?.id || album.id == playingAlbumID {
                albumDiscImages[album.id] = cachedDisc
                trimArtworkCaches()
            }
            return
        }

        guard !inFlightEnrichmentIDs.contains(album.id) else { return }
        let generation = catalogGeneration
        let revision = coverRevisionByAlbumID[album.id, default: 0]
        inFlightEnrichmentIDs.insert(album.id)
        defer { inFlightEnrichmentIDs.remove(album.id) }

        let service = artworkService
        let discResult = await service.resolveDiscArtworkOnly(
            for: album,
            saveToArchive: saveToArchive,
            existingFrontCoverCG: frontCG,
            existingBackdropCG: backdropCG
        )
        guard catalogGeneration == generation,
              coverRevisionByAlbumID[album.id, default: 0] == revision,
              metadataSource == .navidrome,
              downloadDiscArtworkInNavidromeMode else { return }

        if !saveToArchive {
            inMemoryDiscLookupAttemptedIDs.insert(album.id)
            if let discImg = discResult.discImage {
                inMemoryDiscImages[album.id] = discImg
                if inMemoryDiscImages.count > 60, let staleKey = inMemoryDiscImages.keys.first {
                    inMemoryDiscImages.removeValue(forKey: staleKey)
                }
            }
        }
        if let discImg = discResult.discImage, album.id == selectedAlbum?.id || album.id == playingAlbumID {
            albumDiscImages[album.id] = discImg
        }
        if albumBackdrops[album.id] == nil,
           let backdropImg = discResult.ambientBackdrop,
           album.id == selectedAlbum?.id || album.id == playingAlbumID {
            albumBackdrops[album.id] = backdropImg
        }
        enrichedAlbumIDs.insert(album.id)
        trimArtworkCaches()
    }

    private func resolveMusicBrainzEnrichment(for detailedAlbum: DigitalAlbum) async {
        guard !enrichedAlbumIDs.contains(detailedAlbum.id),
              !inFlightEnrichmentIDs.contains(detailedAlbum.id)
        else {
            return
        }
        let generation = catalogGeneration
        let revision = coverRevisionByAlbumID[detailedAlbum.id, default: 0]
        inFlightEnrichmentIDs.insert(detailedAlbum.id)
        defer { inFlightEnrichmentIDs.remove(detailedAlbum.id) }

        let mbResult = await artworkService.resolveMetadataAndArtwork(for: detailedAlbum)
        guard catalogGeneration == generation,
              coverRevisionByAlbumID[detailedAlbum.id, default: 0] == revision else { return }
        _ = applyMusicBrainzResult(mbResult, onto: detailedAlbum)
    }

    private func storeMusicBrainzImages(_ mbResult: DigitalAlbumMusicBrainzResult, forAlbumID albumID: String) {
        if let front = mbResult.frontCoverImage {
            albumFrontCovers[albumID] = MetadataArchiveStore.thumbnailImage(front)
            if let image = albumFrontCovers[albumID] {
                let coverID = albumsByID[albumID]?.coverArtID
                    ?? (selectedAlbum?.id == albumID ? selectedAlbum?.coverArtID : nil)
                ThumbnailImageCache.shared.store(image, for: thumbnailCacheKey(albumID: albumID, coverArtID: coverID))
            }
        }
        if let disc = mbResult.discImage, albumID == selectedAlbum?.id || albumID == playingAlbumID {
            albumDiscImages[albumID] = disc
        }
        if let backdrop = mbResult.ambientCoverBackdrop, albumID == selectedAlbum?.id || albumID == playingAlbumID {
            albumBackdrops[albumID] = backdrop
        }
        trimArtworkCaches()
    }

    @discardableResult
    private func applyMusicBrainzResult(
        _ mbResult: DigitalAlbumMusicBrainzResult,
        onto album: DigitalAlbum
    ) -> DigitalAlbum {
        let enriched = album.applyingMusicBrainzOverlay(mbResult)
        storeMusicBrainzImages(mbResult, forAlbumID: album.id)
        enrichedAlbumIDs.insert(album.id)

        if let idx = albums.firstIndex(where: { $0.id == album.id }) {
            albums[idx] = albums[idx].applyingMusicBrainzOverlay(mbResult)
        }
        if let currentSelected = selectedAlbum, currentSelected.id == album.id {
            if enriched.tracks.isEmpty && !currentSelected.tracks.isEmpty {
                var merged = currentSelected.applyingMusicBrainzOverlay(mbResult)
                merged.tracks = currentSelected.tracks
                selectedAlbum = merged
            } else {
                selectedAlbum = enriched
            }
        }
        hydratedAlbums[enriched.id] = selectedAlbum?.id == enriched.id ? selectedAlbum : enriched
        onAlbumEnriched?(enriched)
        if shouldCacheMetadataToDisk, let config = serverConfig {
            let snapshotAlbums = albums
            let snapshotArtists = artists
            let store = archiveStore
            Task.detached(priority: .userInitiated) {
                store.saveCatalogSnapshot(albums: snapshotAlbums, artists: snapshotArtists, for: config)
            }
        }
        return enriched
    }

    /// Applies a manually selected MusicBrainz cover candidate result (and optional metadata replacement)
    /// to an album in the Navidrome library and notifies the active playback engine if needed.
    @discardableResult
    public func applyManualMusicBrainzResult(
        _ mbResult: DigitalAlbumMusicBrainzResult,
        onto album: DigitalAlbum,
        updateMetadata: Bool
    ) -> DigitalAlbum {
        storeMusicBrainzImages(mbResult, forAlbumID: album.id)
        if mbResult.discImage == nil { albumDiscImages.removeValue(forKey: album.id) }
        if mbResult.ambientCoverBackdrop == nil { albumBackdrops.removeValue(forKey: album.id) }
        enrichedAlbumIDs.insert(album.id)
        coverRevisionByAlbumID[album.id, default: 0] += 1

        guard updateMetadata else {
            return album
        }
        return applyMusicBrainzResult(mbResult, onto: album)
    }

    /// Reverts an album back to its original Navidrome server metadata, tracklist, and cover art,
    /// removing any MusicBrainz overlay/disc scan and preventing automatic MusicBrainz re-enrichment.
    @discardableResult
    public func revertToOriginalNavidromeData(for album: DigitalAlbum) async throws -> DigitalAlbum {
        guard let client else { throw NavidromeError.missingCredentials }
        let generation = catalogGeneration
        inFlightEnrichmentIDs.remove(album.id)
        coverRevisionByAlbumID[album.id, default: 0] += 1

        let originalAlbum = try await client.getAlbum(id: album.id, enrichWithMusicBrainz: false)
        guard catalogGeneration == generation else { return originalAlbum }

        let allowDiskCache = shouldCacheMetadataToDisk
        let coverData: Data?
        if let coverArtID = originalAlbum.coverArtID {
            coverData = try? await client.fetchCoverArtData(coverArtID: coverArtID, size: 600, cacheToDisk: allowDiskCache)
        } else {
            coverData = nil
        }
        guard catalogGeneration == generation else { return originalAlbum }

        let store = archiveStore
        let config = serverConfig
        let (frontCoverCG, ambientBackdropCG) = await Task.detached(priority: .userInitiated) { () -> (CGImage?, CGImage?) in
            let frontCG = coverData.flatMap { MetadataArchiveStore.loadThumbnail(from: $0, maxPixelSize: 1200) }
            let backdropCG = frontCG.flatMap { DiscImageAligner.renderBlurredAmbientBackdrop(from: $0) }
            if allowDiskCache {
                if let config {
                    store.registerServerConfig(config)
                }
                store.saveDigitalAlbum(
                    originalAlbum,
                    resolvedTracks: [],
                    releaseID: originalAlbum.musicBrainzID,
                    releaseGroupID: nil,
                    candidateReleaseIDs: nil,
                    coverLookupDone: true,
                    frontCoverCG: frontCG,
                    discCG: nil,
                    backdropCG: backdropCG,
                    clearExistingDiscIfNil: true,
                    clearExistingCoverIfNil: true,
                    clearExistingResolvedTracks: true,
                    useOriginalSourceMetadata: true,
                    discLookupDone: false,
                    archivedAsNavidromeOriginal: true
                )
            }
            return (frontCG, backdropCG)
        }.value

        guard catalogGeneration == generation else { return originalAlbum }

        let oldThumbKey = thumbnailCacheKey(albumID: album.id, coverArtID: album.coverArtID)
        let newThumbKey = thumbnailCacheKey(albumID: originalAlbum.id, coverArtID: originalAlbum.coverArtID)
        ThumbnailImageCache.shared.removeImage(for: oldThumbKey)
        if newThumbKey != oldThumbKey {
            ThumbnailImageCache.shared.removeImage(for: newThumbKey)
        }

        if let frontCoverCG {
            let fullFront = NSImage(cgImage: frontCoverCG, size: NSSize(width: frontCoverCG.width, height: frontCoverCG.height))
            let thumb = MetadataArchiveStore.thumbnailImage(fullFront) ?? fullFront
            albumFrontCovers[originalAlbum.id] = thumb
            ThumbnailImageCache.shared.store(thumb, for: newThumbKey)
        } else {
            albumFrontCovers.removeValue(forKey: originalAlbum.id)
        }

        albumDiscImages.removeValue(forKey: originalAlbum.id)
        if let ambientBackdropCG {
            albumBackdrops[originalAlbum.id] = NSImage(
                cgImage: ambientBackdropCG,
                size: NSSize(width: ambientBackdropCG.width, height: ambientBackdropCG.height)
            )
        } else {
            albumBackdrops.removeValue(forKey: originalAlbum.id)
        }

        coverRevisionByAlbumID[originalAlbum.id, default: 0] += 1
        enrichedAlbumIDs.insert(originalAlbum.id)
        trimArtworkCaches()

        var summary = originalAlbum
        summary.tracks = []
        if let idx = albums.firstIndex(where: { $0.id == originalAlbum.id }) {
            albums[idx] = summary
        }
        if selectedAlbum?.id == originalAlbum.id {
            selectedAlbum = originalAlbum
        }
        if var results = searchResults,
           let sIdx = results.albums.firstIndex(where: { $0.id == originalAlbum.id }) {
            results.albums[sIdx] = summary
            searchResults = results
        }
        hydratedAlbums[originalAlbum.id] = originalAlbum
        inMemoryDiscImages.removeValue(forKey: originalAlbum.id)
        onAlbumEnriched?(originalAlbum)

        if allowDiskCache, let config {
            let snapshotAlbums = albums
            let snapshotArtists = artists
            Task.detached(priority: .userInitiated) {
                store.saveCatalogSnapshot(albums: snapshotAlbums, artists: snapshotArtists, for: config)
            }
        }
        return originalAlbum
    }

    /// Hydrates a `DigitalAlbum` with previously saved metadata, complete track list,
    /// front cover, disc scan, and ambient backdrop from its dedicated subfolder.
    private func hydrateAlbum(
        _ summary: DigitalAlbum,
        from bundle: MetadataArchiveStore.LoadedDigitalAlbumBundle,
        serverID: UUID,
        preserveOriginalMetadata: Bool = false,
        includeDiscArtwork: Bool = true
    ) -> DigitalAlbum {
        let serverSource = MediaSourceType.navidrome(serverID: serverID)
        let savedTracks = bundle.songs?.digitalTracks.map { track in
            applyingLiveStats(to: track.withSource(serverSource))
        } ?? []
        var working = summary.withSource(serverSource, tracksOverride: savedTracks.isEmpty ? nil : savedTracks)
        if !preserveOriginalMetadata && bundle.info.useOriginalSourceMetadata != true {
            let resolvedTracks = bundle.songs?.resolvedTracks ?? []
            working = working.applyingMusicBrainzOverlay(
                albumTitle: bundle.info.albumTitle,
                artistName: bundle.info.artistName,
                year: bundle.info.year,
                genre: bundle.info.genre,
                releaseID: bundle.info.musicBrainzReleaseID,
                resolvedTracks: resolvedTracks.map { ($0.discNumber, $0.trackNumber, $0.title, $0.artist, $0.recordingID) }
            )
        }
        working = applyingLiveStats(to: working)

        if let frontCG = bundle.frontCoverCG {
            albumFrontCovers[summary.id] = NSImage(cgImage: frontCG, size: NSSize(width: frontCG.width, height: frontCG.height))
        } else {
            albumFrontCovers.removeValue(forKey: summary.id)
        }
        if includeDiscArtwork, let discCG = bundle.discCG {
            albumDiscImages[summary.id] = NSImage(cgImage: discCG, size: NSSize(width: discCG.width, height: discCG.height))
        } else {
            albumDiscImages.removeValue(forKey: summary.id)
        }
        if let backdropCG = bundle.backdropCG {
            albumBackdrops[summary.id] = NSImage(cgImage: backdropCG, size: NSSize(width: backdropCG.width, height: backdropCG.height))
        } else {
            albumBackdrops.removeValue(forKey: summary.id)
        }
        trimArtworkCaches()

        if bundle.info.coverLookupDone || bundle.info.useOriginalSourceMetadata == true {
            enrichedAlbumIDs.insert(summary.id)
        }
        hydratedAlbums[working.id] = working
        return working
    }

    private func restoreArchivedLibrary(for config: NavidromeServerConfig) {
        guard shouldCacheMetadataToDisk else { return }
        hydratedAlbums.removeAll()
        catalogGeneration = UUID()
        let generation = catalogGeneration
        let store = archiveStore
        let preserveOriginal = (metadataSource == .navidrome)
        Task(priority: .userInitiated) { [weak self] in
            let restored = await Task.detached(priority: .userInitiated) { () -> ([DigitalAlbum], [DigitalArtist], MetadataArchiveStore.StoredStatsSnapshot?)? in
                guard let snapshot = store.loadCatalogSnapshot(for: config) else { return nil }
                let source = MediaSourceType.navidrome(serverID: config.id)
                let statsSnapshot = store.loadStatsSnapshot(for: config)
                return (
                    snapshot.albums.map { store.hydrateMetadataOnly($0.withSource(source), preserveOriginalMetadata: preserveOriginal) },
                    snapshot.artists.map { $0.withSource(source) },
                    statsSnapshot
                )
            }.value
            guard let self, self.catalogGeneration == generation, self.serverConfig?.id == config.id,
                  let restored else { return }
            if let stats = restored.2 {
                let source = MediaSourceType.navidrome(serverID: config.id)
                self.trackStatsByID = stats.trackStatsByID
                self.albumStatsByID = stats.albumStatsByID
                self.allSyncedTracks = stats.tracks.map { $0.withSource(source) }
                self.lastStatsSyncDate = stats.updatedAt
            }
            self.albums = restored.0.map { self.applyingLiveStats(to: $0) }
            self.artists = restored.1
        }
    }

    public func performSearch(query: String) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = nil
            isSearching = false
            return
        }
        guard let client, isConnected else { return }

        isSearching = true
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            do {
                let res = try await client.search3(query: trimmed)
                guard !Task.isCancelled else { return }
                self.searchResults = res
            } catch {
                if !Task.isCancelled {
                    self.errorMessage = error.localizedDescription
                }
            }
            self.isSearching = false
        }
    }

    public func loadCoverArtIfNeeded(coverArtID: String?, size: Int = 300) {
        guard let coverArtID, coverArtImages[coverArtID] == nil,
              inFlightArtIDs.insert(coverArtID).inserted else { return }
        Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            defer { self.inFlightArtIDs.remove(coverArtID) }
            if let image = await self.thumbnailImage(albumID: nil, coverArtID: coverArtID) {
                self.coverArtImages[coverArtID] = image
                self.trimArtworkCaches()
            }
        }
    }

    public func disconnect(clearCredentials: Bool) {
        hydratedAlbums.removeAll()
        catalogGeneration = UUID()
        archiveLoadIDs.removeAll()
        playingAlbumID = nil
        searchTask?.cancel()
        periodicStatsTask?.cancel()
        periodicStatsTask = nil
        metadataSourceChangeTask?.cancel()
        metadataSourceChangeTask = nil
        inFlightEnrichmentIDs.removeAll()
        inFlightStatsAlbumIDs.removeAll()
        if clearCredentials, let id = serverConfig?.id {
            NavidromeCredentialStore.deletePassword(forServerID: id)
            UserDefaults.standard.removeObject(forKey: Self.configDefaultsKey)
            serverConfig = nil
            client = nil
        }
        isConnected = false
        albums = []
        artists = []
        selectedAlbum = nil
        searchResults = nil
        trackStatsByID.removeAll()
        albumStatsByID.removeAll()
        allSyncedTracks = []
        lastStatsSyncDate = nil
        coverArtImages.removeAll()
        albumFrontCovers.removeAll()
        albumDiscImages.removeAll()
        albumBackdrops.removeAll()
        inMemoryDiscImages.removeAll()
        inMemoryDiscLookupAttemptedIDs.removeAll()
        coverRevisionByAlbumID.removeAll()
        enrichedAlbumIDs.removeAll()
        errorMessage = nil
        serverStatusMessage = clearCredentials ? "Not configured" : "Disconnected"
    }

    private func loadSavedConfig() {
        guard let data = UserDefaults.standard.data(forKey: Self.configDefaultsKey),
              let decoded = try? JSONDecoder().decode(NavidromeServerConfig.self, from: data)
        else {
            return
        }
        self.serverConfig = decoded
        self.client = NavidromeClient(config: decoded)
        self.serverStatusMessage = "\(decoded.name) (Saved)"
        restoreArchivedLibrary(for: decoded)
    }

    private func saveConfig(_ config: NavidromeServerConfig) {
        self.serverConfig = config
        if let encoded = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(encoded, forKey: Self.configDefaultsKey)
        }
    }

    // MARK: - 1-5 Star Ratings (Navidrome setRating.view)

    /// Sets the Navidrome 1–5 star rating (or `0` to clear) on a track with optimistic UI update.
    public func setRating(_ rating: Int, forTrack track: DigitalTrack) {
        let clamped = max(0, min(5, rating))
        let previousStats = trackStatsByID[track.id] ?? NavidromeMediaStats(
            playCount: track.playCount,
            lastPlayed: track.lastPlayed,
            userRating: track.userRating,
            isStarred: track.isStarred
        )
        var nextStats = previousStats
        nextStats.userRating = clamped

        applyLocalTrackStatsUpdate(trackID: track.id, albumID: track.albumID, stats: nextStats)
        onRatingUpdated?(track.id, clamped, false)
        offlineDownloads.applyRatingUpdate(trackID: track.id, rating: clamped)

        guard let client else { return }
        let generation = catalogGeneration
        Task { [weak self] in
            do {
                try await client.setRating(id: track.id, rating: clamped)
                await self?.persistStatsSnapshotIfNeeded()
            } catch {
                guard let self, self.catalogGeneration == generation else { return }
                self.applyLocalTrackStatsUpdate(trackID: track.id, albumID: track.albumID, stats: previousStats)
                self.onRatingUpdated?(track.id, previousStats.userRating, false)
                self.offlineDownloads.applyRatingUpdate(trackID: track.id, rating: previousStats.userRating)
                self.errorMessage = "Could not update track rating: \(error.localizedDescription)"
            }
        }
    }

    /// Sets the Navidrome 1–5 star rating (or `0` to clear) on an album with optimistic UI update.
    public func setRating(_ rating: Int, forAlbum album: DigitalAlbum) {
        let clamped = max(0, min(5, rating))
        let previousStats = albumStatsByID[album.id] ?? NavidromeMediaStats(
            playCount: album.playCount,
            lastPlayed: album.lastPlayed,
            userRating: album.userRating,
            isStarred: album.isStarred
        )
        var nextStats = previousStats
        nextStats.userRating = clamped

        applyLocalAlbumStatsUpdate(albumID: album.id, stats: nextStats)
        onRatingUpdated?(album.id, clamped, true)

        guard let client else { return }
        let generation = catalogGeneration
        let updatedAlbum = (hydratedAlbums[album.id] ?? album).withRating(clamped)
        let shouldCache = shouldCacheMetadataToDisk
        let store = archiveStore
        if shouldCache {
            Task.detached(priority: .utility) {
                store.updateArchivedAlbumStats(updatedAlbum)
            }
        }
        Task { [weak self] in
            do {
                try await client.setRating(id: album.id, rating: clamped)
                await self?.persistStatsSnapshotIfNeeded()
            } catch {
                guard let self, self.catalogGeneration == generation else { return }
                self.applyLocalAlbumStatsUpdate(albumID: album.id, stats: previousStats)
                self.onRatingUpdated?(album.id, previousStats.userRating, true)
                if shouldCache {
                    let reverted = updatedAlbum.withRating(previousStats.userRating)
                    Task.detached(priority: .utility) {
                        store.updateArchivedAlbumStats(reverted)
                    }
                }
                self.errorMessage = "Could not update album rating: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Playback Stats Sync Across Devices

    private func startPeriodicStatsSync() {
        periodicStatsTask?.cancel()
        periodicStatsTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 90_000_000_000)
                guard !Task.isCancelled, let self, self.isConnected else { continue }
                await self.syncLibraryStats(showProgress: false)
            }
        }
    }

    /// Fetches all song & album play counts, last-played timestamps, and star ratings from Navidrome
    /// so playback from all connected devices stays in sync.
    public func syncLibraryStats(showProgress: Bool = true) async {
        guard let client, let config = serverConfig, !isSyncingStats else { return }
        let generation = catalogGeneration
        if showProgress { isSyncingStats = true }
        defer { if showProgress { isSyncingStats = false } }

        do {
            async let albumCatalogTask = client.fetchEntireAlbumCatalog()
            async let songCatalogTask = client.fetchEntireSongCatalog()
            let (serverAlbums, serverSongs) = try await (albumCatalogTask, songCatalogTask)
            guard !Task.isCancelled, catalogGeneration == generation, serverConfig?.id == config.id else { return }

            var nextTrackStats = trackStatsByID
            for track in serverSongs {
                nextTrackStats[track.id] = NavidromeMediaStats(
                    playCount: track.playCount,
                    lastPlayed: track.lastPlayed,
                    userRating: track.userRating,
                    isStarred: track.isStarred
                )
            }

            // Also compute aggregated song play counts per album in case an OpenSubsonic server
            // omits album-level playCount or only updates song playCount.
            let songStatsByAlbum = Dictionary(grouping: serverSongs, by: \.albumID)
            var nextAlbumStats = albumStatsByID
            for serverAlbum in serverAlbums {
                let songsForAlbum = songStatsByAlbum[serverAlbum.id] ?? []
                let songPlaySum = songsForAlbum.reduce(0) { $0 + $1.playCount }
                let latestSongPlay = songsForAlbum.compactMap(\.lastPlayed).max()
                let resolvedPlayCount = max(serverAlbum.playCount, songPlaySum)
                let resolvedLastPlayed = [serverAlbum.lastPlayed, latestSongPlay].compactMap { $0 }.max()
                nextAlbumStats[serverAlbum.id] = NavidromeMediaStats(
                    playCount: resolvedPlayCount,
                    lastPlayed: resolvedLastPlayed,
                    userRating: serverAlbum.userRating,
                    isStarred: serverAlbum.isStarred
                )
            }

            trackStatsByID = nextTrackStats
            albumStatsByID = nextAlbumStats
            allSyncedTracks = serverSongs
            lastStatsSyncDate = Date()

            let serverAddedAtByID = Dictionary(
                serverAlbums.compactMap { alb in alb.addedAt.map { (alb.id, $0) } },
                uniquingKeysWith: { _, latest in latest }
            )
            if !serverAddedAtByID.isEmpty {
                var didBackfillAddedAt = false
                var updatedAlbums = albums
                for idx in updatedAlbums.indices where updatedAlbums[idx].addedAt == nil {
                    if let addedAt = serverAddedAtByID[updatedAlbums[idx].id] {
                        updatedAlbums[idx] = updatedAlbums[idx].withAddedAt(addedAt)
                        didBackfillAddedAt = true
                    }
                }
                if didBackfillAddedAt {
                    albums = updatedAlbums
                }
            }

            mergeStatsIntoLoadedAlbums()
            offlineDownloads.applyStatsUpdate(trackStats: nextTrackStats)
            onStatsUpdated?(nextTrackStats)

            if shouldCacheMetadataToDisk {
                let store = archiveStore
                let snapshotAlbums = albums
                let snapshotArtists = artists
                Task.detached(priority: .utility) {
                    store.saveStatsSnapshot(
                        albumStatsByID: nextAlbumStats,
                        trackStatsByID: nextTrackStats,
                        tracks: serverSongs,
                        for: config
                    )
                    store.saveCatalogSnapshot(albums: snapshotAlbums, artists: snapshotArtists, for: config)
                }
            }
        } catch {
            if showProgress {
                errorMessage = "Stats sync failed: \(error.localizedDescription)"
            }
        }
    }

    /// Refreshes live server stats for a single album (and its tracks) in the background.
    public func refreshAlbumStats(albumID: String) async {
        guard let client, let config = serverConfig, isConnected else { return }
        guard inFlightStatsAlbumIDs.insert(albumID).inserted else { return }
        defer { inFlightStatsAlbumIDs.remove(albumID) }

        let generation = catalogGeneration
        guard let serverAlbum = try? await client.getAlbum(id: albumID, enrichWithMusicBrainz: false) else {
            return
        }
        guard !Task.isCancelled, catalogGeneration == generation, serverConfig?.id == config.id else { return }

        for track in serverAlbum.tracks {
            trackStatsByID[track.id] = NavidromeMediaStats(
                playCount: track.playCount,
                lastPlayed: track.lastPlayed,
                userRating: track.userRating,
                isStarred: track.isStarred
            )
        }
        albumStatsByID[serverAlbum.id] = NavidromeMediaStats(
            playCount: max(serverAlbum.playCount, serverAlbum.tracks.reduce(0) { $0 + $1.playCount }),
            lastPlayed: ([serverAlbum.lastPlayed] + serverAlbum.tracks.map(\.lastPlayed)).compactMap { $0 }.max(),
            userRating: serverAlbum.userRating,
            isStarred: serverAlbum.isStarred
        )

        mergeStatsIntoLoadedAlbums(targetAlbumID: albumID)
        offlineDownloads.applyStatsUpdate(trackStats: trackStatsByID)
        onStatsUpdated?(trackStatsByID)

        if shouldCacheMetadataToDisk, let updated = hydratedAlbums[albumID] {
            let store = archiveStore
            Task.detached(priority: .utility) {
                store.updateArchivedAlbumStats(updated)
            }
        }
    }

    /// Optimistically bumps local play count upon scrobble and confirms from the server shortly after.
    public func recordLocalScrobble(for track: DigitalTrack) {
        let now = Date()
        var trackStats = trackStatsByID[track.id] ?? NavidromeMediaStats(
            playCount: track.playCount,
            lastPlayed: track.lastPlayed,
            userRating: track.userRating,
            isStarred: track.isStarred
        )
        trackStats.playCount += 1
        trackStats.lastPlayed = now
        applyLocalTrackStatsUpdate(trackID: track.id, albumID: track.albumID, stats: trackStats)

        var albumStats = albumStatsByID[track.albumID] ?? NavidromeMediaStats()
        albumStats.playCount += 1
        albumStats.lastPlayed = now
        applyLocalAlbumStatsUpdate(albumID: track.albumID, stats: albumStats)

        offlineDownloads.applyStatsUpdate(trackStats: [track.id: trackStats])
        onStatsUpdated?([track.id: trackStats])

        let trackID = track.id
        let albumID = track.albumID
        let generation = catalogGeneration
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self, self.catalogGeneration == generation, let client = self.client else { return }
            if let freshSong = try? await client.getSong(id: trackID) {
                let confirmed = NavidromeMediaStats(
                    playCount: freshSong.playCount,
                    lastPlayed: freshSong.lastPlayed ?? now,
                    userRating: freshSong.userRating,
                    isStarred: freshSong.isStarred
                )
                self.applyLocalTrackStatsUpdate(trackID: trackID, albumID: albumID, stats: confirmed)
                self.offlineDownloads.applyStatsUpdate(trackStats: [trackID: confirmed])
                self.onStatsUpdated?([trackID: confirmed])
            }
            await self.refreshAlbumStats(albumID: albumID)
        }
    }

    // MARK: - Apple Music-Style Offline Downloads

    public func downloadTrack(_ track: DigitalTrack, album: DigitalAlbum? = nil) {
        guard let client else { return }
        let resolvedAlbum = album ?? hydratedAlbums[track.albumID] ?? albumsByID[track.albumID]
        Task { [weak self] in
            guard let self else { return }
            do {
                let rawURL = try await client.streamURL(forTrackID: track.id, format: .raw, maxBitRateKbps: 0)
                self.offlineDownloads.downloadTrack(
                    track,
                    albumTitle: resolvedAlbum?.title ?? track.album,
                    albumArtist: resolvedAlbum?.artist ?? track.artist,
                    coverArtID: resolvedAlbum?.coverArtID ?? track.coverArtID ?? track.albumID,
                    streamURL: rawURL
                )
                if let resolvedAlbum {
                    self.loadArchivedFrontCoverIfNeeded(for: resolvedAlbum.id)
                }
            } catch {
                self.errorMessage = "Could not start download: \(error.localizedDescription)"
            }
        }
    }

    public func downloadAlbum(_ album: DigitalAlbum) {
        guard let client else { return }
        Task { [weak self] in
            guard let self else { return }
            let tracks: [DigitalTrack]
            if !album.tracks.isEmpty {
                tracks = album.tracks
            } else {
                tracks = await self.resolveTracks(for: album)
            }
            guard !tracks.isEmpty else {
                self.errorMessage = "No tracks found to download for \"\(album.title)\"."
                return
            }
            var fullAlbum = album
            fullAlbum.tracks = tracks
            var streamURLs: [String: URL] = [:]
            for trk in tracks {
                if let url = try? await client.streamURL(forTrackID: trk.id, format: .raw, maxBitRateKbps: 0) {
                    streamURLs[trk.id] = url
                }
            }
            self.offlineDownloads.downloadAlbum(fullAlbum) { streamURLs[$0.id] }
            self.loadArchivedFrontCoverIfNeeded(for: fullAlbum.id)
        }
    }

    public func cancelTrackDownload(_ trackID: String) {
        offlineDownloads.cancelDownload(trackID: trackID)
    }

    public func cancelAlbumDownload(_ album: DigitalAlbum) {
        let tracks = !album.tracks.isEmpty ? album.tracks : (hydratedAlbums[album.id]?.tracks ?? [])
        let trackIDs = tracks.map(\.id) + offlineDownloads.downloadedTracks(forAlbumID: album.id).map(\.id)
        offlineDownloads.cancelAlbumDownload(trackIDs: Array(Set(trackIDs)))
    }

    public func removeTrackDownload(_ trackID: String) {
        offlineDownloads.removeDownload(trackID: trackID)
    }

    public func removeAlbumDownload(_ albumID: String) {
        offlineDownloads.removeAlbumDownload(albumID: albumID)
    }

    // MARK: - Internal Live Stats Helpers

    private func applyingLiveStats(to track: DigitalTrack) -> DigitalTrack {
        guard let stats = trackStatsByID[track.id] else { return track }
        return track.withPlaybackStats(
            playCount: stats.playCount,
            lastPlayed: stats.lastPlayed,
            userRating: stats.userRating,
            isStarred: stats.isStarred
        )
    }

    private func applyingLiveStats(to album: DigitalAlbum) -> DigitalAlbum {
        let aStats = albumStatsByID[album.id]
        let updatedTracks = album.tracks.map { applyingLiveStats(to: $0) }
        var copy = album
        if !updatedTracks.isEmpty {
            copy.tracks = updatedTracks
        }
        if let aStats {
            copy = copy.withPlaybackStats(
                playCount: aStats.playCount,
                lastPlayed: aStats.lastPlayed,
                userRating: aStats.userRating,
                isStarred: aStats.isStarred
            )
        }
        return copy
    }

    private func applyLocalTrackStatsUpdate(trackID: String, albumID: String, stats: NavidromeMediaStats) {
        trackStatsByID[trackID] = stats

        if let sIdx = allSyncedTracks.firstIndex(where: { $0.id == trackID }) {
            allSyncedTracks[sIdx] = allSyncedTracks[sIdx].withPlaybackStats(
                playCount: stats.playCount,
                lastPlayed: stats.lastPlayed,
                userRating: stats.userRating,
                isStarred: stats.isStarred
            )
        }
        if var hydrated = hydratedAlbums[albumID] {
            hydrated.tracks = hydrated.tracks.map {
                $0.id == trackID ? $0.withPlaybackStats(
                    playCount: stats.playCount,
                    lastPlayed: stats.lastPlayed,
                    userRating: stats.userRating,
                    isStarred: stats.isStarred
                ) : $0
            }
            hydratedAlbums[albumID] = hydrated
            if selectedAlbum?.id == albumID {
                selectedAlbum = hydrated
            }
        } else if var sel = selectedAlbum, sel.id == albumID {
            sel.tracks = sel.tracks.map {
                $0.id == trackID ? $0.withPlaybackStats(
                    playCount: stats.playCount,
                    lastPlayed: stats.lastPlayed,
                    userRating: stats.userRating,
                    isStarred: stats.isStarred
                ) : $0
            }
            selectedAlbum = sel
        }
        if var results = searchResults, let tIdx = results.tracks.firstIndex(where: { $0.id == trackID }) {
            results.tracks[tIdx] = results.tracks[tIdx].withPlaybackStats(
                playCount: stats.playCount,
                lastPlayed: stats.lastPlayed,
                userRating: stats.userRating,
                isStarred: stats.isStarred
            )
            searchResults = results
        }
    }

    private func applyLocalAlbumStatsUpdate(albumID: String, stats: NavidromeMediaStats) {
        albumStatsByID[albumID] = stats

        if let idx = albums.firstIndex(where: { $0.id == albumID }) {
            albums[idx] = albums[idx].withPlaybackStats(
                playCount: stats.playCount,
                lastPlayed: stats.lastPlayed,
                userRating: stats.userRating,
                isStarred: stats.isStarred
            )
        }
        if let hydrated = hydratedAlbums[albumID] {
            let next = hydrated.withPlaybackStats(
                playCount: stats.playCount,
                lastPlayed: stats.lastPlayed,
                userRating: stats.userRating,
                isStarred: stats.isStarred
            )
            hydratedAlbums[albumID] = next
            if selectedAlbum?.id == albumID {
                selectedAlbum = next
            }
        } else if let sel = selectedAlbum, sel.id == albumID {
            selectedAlbum = sel.withPlaybackStats(
                playCount: stats.playCount,
                lastPlayed: stats.lastPlayed,
                userRating: stats.userRating,
                isStarred: stats.isStarred
            )
        }
        if var results = searchResults, let aIdx = results.albums.firstIndex(where: { $0.id == albumID }) {
            results.albums[aIdx] = results.albums[aIdx].withPlaybackStats(
                playCount: stats.playCount,
                lastPlayed: stats.lastPlayed,
                userRating: stats.userRating,
                isStarred: stats.isStarred
            )
            searchResults = results
        }
    }

    private func mergeStatsIntoLoadedAlbums(targetAlbumID: String? = nil) {
        var nextAlbums = albums
        var albumsChanged = false
        for idx in nextAlbums.indices {
            let id = nextAlbums[idx].id
            if let targetAlbumID, id != targetAlbumID { continue }
            let merged = applyingLiveStats(to: nextAlbums[idx])
            if merged != nextAlbums[idx] {
                nextAlbums[idx] = merged
                albumsChanged = true
            }
        }
        if albumsChanged {
            albums = nextAlbums
        }

        if let targetAlbumID {
            if let hydrated = hydratedAlbums[targetAlbumID] {
                let updated = applyingLiveStats(to: hydrated)
                hydratedAlbums[targetAlbumID] = updated
                if selectedAlbum?.id == targetAlbumID {
                    selectedAlbum = updated
                }
            } else if let sel = selectedAlbum, sel.id == targetAlbumID {
                selectedAlbum = applyingLiveStats(to: sel)
            }
        } else {
            for (id, hydrated) in hydratedAlbums {
                hydratedAlbums[id] = applyingLiveStats(to: hydrated)
            }
            if let sel = selectedAlbum {
                selectedAlbum = applyingLiveStats(to: sel)
            }
        }
    }

    private func persistStatsSnapshotIfNeeded() async {
        guard shouldCacheMetadataToDisk, let config = serverConfig else { return }
        let store = archiveStore
        let tracks = trackStatsByID
        let albums = albumStatsByID
        let syncedTracks = allSyncedTracks
        await Task.detached(priority: .utility) {
            store.saveStatsSnapshot(
                albumStatsByID: albums,
                trackStatsByID: tracks,
                tracks: syncedTracks,
                for: config
            )
        }.value
    }
}

private struct DeckWidthPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 1200
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private enum BrowseLayout: String, CaseIterable, Identifiable {
    case albums = "Albums"
    case tracks = "Tracks"
    var id: String { rawValue }
}

private enum SidebarDestination: Hashable {
    case library
    case downloaded
    case playStats
    case playlist(UUID)
}

private enum PlayStatsTab: String, CaseIterable, Identifiable {
    case topSongs = "Most Played Songs"
    case topAlbums = "Most Played Albums"
    case recentlyPlayed = "Recently Played"
    case topRated = "Top Rated"
    var id: String { rawValue }
}

/// Separate unified Digital Media Library view rendered in `.digitalLibrary` mode.
/// Sources (local computer folders, SMB network shares, and Navidrome servers) are configured in Settings.
public struct DigitalPlayerView: View {
    private static let minSidebarWidth: CGFloat = 232
    private static let maxSidebarWidth: CGFloat = 272

    private struct PendingAlbumScroll: Equatable {
        let albumID: String
        let nonce: UUID
    }

    private struct ActiveTrackIdentity: Equatable {
        let trackID: String?
        let albumID: String?
    }

    private var activeTrackPublisher: AnyPublisher<ActiveTrackIdentity, Never> {
        digitalEngine.$currentTrack
            .map { ActiveTrackIdentity(trackID: $0?.id, albumID: $0?.albumID) }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    @ObservedObject var localLibrary: LocalMusicLibraryManager
    let digitalEngine: DigitalAudioPlayerEngine
    @ObservedObject var navidrome: NavidromeServerManager
    @ObservedObject var offlineDownloads: OfflineDownloadManager
    @ObservedObject var playlistManager: PlaylistManager
    @Binding var playerMode: AppPlayerMode

    @AppStorage("digitalLibrary.albumSortOption") private var albumSortOptionRaw: String = AlbumSortOption.name.rawValue
    @AppStorage("digitalLibrary.albumSortReversed") private var albumSortReversed: Bool = false
    @AppStorage("digitalLibrary.trackSortOption") private var trackSortOptionRaw: String = TrackSortOption.name.rawValue
    @AppStorage("digitalLibrary.trackSortReversed") private var trackSortReversed: Bool = false
    @AppStorage(AppThemeDefaults.christmasThemeKey) private var christmasThemeEnabled: Bool = false

    @State private var browseLayout: BrowseLayout = .albums
    @State private var sidebarDestination: SidebarDestination = .library
    @State private var playStatsTab: PlayStatsTab = .topSongs
    @State private var showClearAllDownloadsConfirm: Bool = false
    @State private var selectedLocalAlbum: DigitalAlbum?
    @State private var coverPickerAlbum: DigitalAlbum?
    @State private var searchQuery: String = ""
    @State private var isSearchDropdownOpen: Bool = false
    @State private var pendingAlbumScroll: PendingAlbumScroll?
    @State private var activePlayingTrackID: String?
    @State private var activePlayingAlbumID: String?
    @State private var cachedCombinedAlbums: [DigitalAlbum] = []
    @State private var cachedCombinedTracks: [DigitalTrack] = []
    @State private var cachedCombinedTracksDuration: TimeInterval = 0
    @State private var hasInitializedCatalogCache: Bool = false
    @State private var catalogRefreshTask: Task<Void, Never>?
    @FocusState private var isSearchFieldFocused: Bool

    // Playlist creation & rename state
    @State private var isCompactPlaylistDrawerOpen: Bool = false
    @State private var isInlineCreatingPlaylist: Bool = false
    @State private var inlineNewPlaylistName: String = ""
    @FocusState private var isInlinePlaylistFieldFocused: Bool
    @State private var showNewPlaylistAlert: Bool = false
    @State private var alertNewPlaylistName: String = ""
    @State private var pendingPlaylistTracks: [DigitalTrack] = []
    @State private var renamingPlaylistID: UUID?
    @State private var renamePlaylistName: String = ""

    public init(
        localLibrary: LocalMusicLibraryManager,
        digitalEngine: DigitalAudioPlayerEngine,
        navidrome: NavidromeServerManager,
        offlineDownloads: OfflineDownloadManager? = nil,
        playlistManager: PlaylistManager? = nil,
        playerMode: Binding<AppPlayerMode> = .constant(.digitalLibrary)
    ) {
        self.localLibrary = localLibrary
        self.digitalEngine = digitalEngine
        self.navidrome = navidrome
        self.offlineDownloads = offlineDownloads ?? navidrome.offlineDownloads
        self.playlistManager = playlistManager ?? .shared
        self._playerMode = playerMode
    }

    private var activeSelectedAlbum: DigitalAlbum? {
        navidrome.selectedAlbum ?? selectedLocalAlbum
    }

    private var totalAlbumCount: Int {
        localLibrary.albums.count + navidrome.albums.count
    }

    private var isCatalogEmpty: Bool {
        localLibrary.albums.isEmpty && navidrome.albums.isEmpty && localLibrary.tracks.isEmpty
    }

    private var albumSortOption: AlbumSortOption {
        AlbumSortOption(rawValue: albumSortOptionRaw) ?? .name
    }

    private var trackSortOption: TrackSortOption {
        TrackSortOption(rawValue: trackSortOptionRaw) ?? .name
    }

    private var combinedAlbums: [DigitalAlbum] {
        if hasInitializedCatalogCache {
            return cachedCombinedAlbums
        }
        let tracks = Self.computeCombinedTracks(
            localTracks: localLibrary.tracks,
            remoteAlbums: navidrome.albums,
            syncedRemoteTracks: navidrome.allSyncedTracks,
            trackStatsByID: navidrome.trackStatsByID,
            sortBy: trackSortOption,
            reversed: trackSortReversed
        )
        return Self.computeCombinedAlbums(
            local: localLibrary.albums,
            remote: navidrome.albums,
            albumStatsByID: navidrome.albumStatsByID,
            tracksForDerivation: tracks,
            sortBy: albumSortOption,
            reversed: albumSortReversed
        )
    }

    private var combinedTracks: [DigitalTrack] {
        if hasInitializedCatalogCache {
            return cachedCombinedTracks
        }
        return Self.computeCombinedTracks(
            localTracks: localLibrary.tracks,
            remoteAlbums: navidrome.albums,
            syncedRemoteTracks: navidrome.allSyncedTracks,
            trackStatsByID: navidrome.trackStatsByID,
            sortBy: trackSortOption,
            reversed: trackSortReversed
        )
    }

    private static func computeCombinedAlbums(
        local: [DigitalAlbum],
        remote: [DigitalAlbum],
        albumStatsByID: [String: NavidromeMediaStats],
        tracksForDerivation: [DigitalTrack],
        sortBy option: AlbumSortOption,
        reversed: Bool
    ) -> [DigitalAlbum] {
        var ratingSumsByAlbumID: [String: (sum: Int, count: Int)] = [:]
        var latestTrackAddedByAlbumID: [String: Date] = [:]
        for track in tracksForDerivation {
            if track.userRating > 0 {
                let current = ratingSumsByAlbumID[track.albumID] ?? (0, 0)
                ratingSumsByAlbumID[track.albumID] = (current.sum + track.userRating, current.count + 1)
            }
            if let trackAddedAt = track.addedAt {
                if let existing = latestTrackAddedByAlbumID[track.albumID] {
                    if trackAddedAt > existing {
                        latestTrackAddedByAlbumID[track.albumID] = trackAddedAt
                    }
                } else {
                    latestTrackAddedByAlbumID[track.albumID] = trackAddedAt
                }
            }
        }
        let derivedRatingsByAlbumID = ratingSumsByAlbumID.mapValues {
            Double($0.sum) / Double($0.count)
        }

        let merged = (local + remote).map { album -> DigitalAlbum in
            var updated = album
            if updated.addedAt == nil, let fallbackAddedAt = latestTrackAddedByAlbumID[updated.id] {
                updated = updated.withAddedAt(fallbackAddedAt)
            }
            if case .navidrome = updated.source, let stats = albumStatsByID[updated.id] {
                updated = updated.withPlaybackStats(
                    playCount: max(updated.playCount, stats.playCount),
                    lastPlayed: [updated.lastPlayed, stats.lastPlayed].compactMap { $0 }.max(),
                    userRating: stats.userRating,
                    isStarred: stats.isStarred
                )
            }
            return updated
        }

        return DigitalCatalogSorter.sortAlbums(
            merged,
            by: option,
            reversed: reversed,
            derivedRatingsByAlbumID: derivedRatingsByAlbumID
        )
    }

    private static func computeCombinedTracks(
        localTracks: [DigitalTrack],
        remoteAlbums: [DigitalAlbum],
        syncedRemoteTracks: [DigitalTrack] = [],
        trackStatsByID: [String: NavidromeMediaStats] = [:],
        sortBy option: TrackSortOption = .name,
        reversed: Bool = false
    ) -> [DigitalTrack] {
        var seenIDs = Set(localTracks.map(\.id))
        var result = localTracks
        func overlayLiveStats(_ track: DigitalTrack) -> DigitalTrack {
            guard case .navidrome = track.source, let stats = trackStatsByID[track.id] else {
                return track
            }
            let targetRating = max(0, min(5, stats.userRating))
            let targetPlayCount = max(0, stats.playCount)
            let targetLastPlayed = stats.lastPlayed ?? track.lastPlayed
            if track.playCount == targetPlayCount,
               track.lastPlayed == targetLastPlayed,
               track.userRating == targetRating,
               track.isStarred == stats.isStarred {
                return track
            }
            return track.withPlaybackStats(
                playCount: stats.playCount,
                lastPlayed: stats.lastPlayed,
                userRating: stats.userRating,
                isStarred: stats.isStarred
            )
        }
        for track in syncedRemoteTracks where seenIDs.insert(track.id).inserted {
            result.append(overlayLiveStats(track))
        }
        for album in remoteAlbums where !album.tracks.isEmpty {
            for track in album.tracks where seenIDs.insert(track.id).inserted {
                result.append(overlayLiveStats(track))
            }
        }
        return DigitalCatalogSorter.sortTracks(result, by: option, reversed: reversed)
    }

    private func scheduleCatalogRefresh() {
        catalogRefreshTask?.cancel()
        catalogRefreshTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard !Task.isCancelled else { return }
            refreshCombinedCatalog()
        }
    }

    private func refreshCombinedCatalog() {
        catalogRefreshTask?.cancel()
        catalogRefreshTask = nil
        let sortedTracks = Self.computeCombinedTracks(
            localTracks: localLibrary.tracks,
            remoteAlbums: navidrome.albums,
            syncedRemoteTracks: navidrome.allSyncedTracks,
            trackStatsByID: navidrome.trackStatsByID,
            sortBy: trackSortOption,
            reversed: trackSortReversed
        )
        cachedCombinedTracks = sortedTracks
        cachedCombinedTracksDuration = sortedTracks.reduce(0.0) { $0 + max(0, $1.duration) }
        cachedCombinedAlbums = Self.computeCombinedAlbums(
            local: localLibrary.albums,
            remote: navidrome.albums,
            albumStatsByID: navidrome.albumStatsByID,
            tracksForDerivation: sortedTracks,
            sortBy: albumSortOption,
            reversed: albumSortReversed
        )
        hasInitializedCatalogCache = true
    }

    public var body: some View {
        VStack(spacing: 0) {
            DigitalNowPlayingDeckContainer(
                localLibrary: localLibrary,
                digitalEngine: digitalEngine,
                navidrome: navidrome,
                offlineDownloads: offlineDownloads,
                playerMode: $playerMode,
                browseLayout: $browseLayout,
                searchQuery: $searchQuery,
                isSearchDropdownOpen: $isSearchDropdownOpen,
                isSearchFieldFocused: $isSearchFieldFocused,
                onReopenSearchDropdown: reopenSearchDropdownIfNeeded,
                onBrowseLayoutSelected: {
                    sidebarDestination = .library
                }
            )
            .zIndex(2)

            // Crisp machined horizontal seam between top deck and lower LCD bays
            VStack(spacing: 0) {
                Rectangle().fill(Color.black.opacity(0.18)).frame(height: 1)
                Rectangle().fill(Color.white.opacity(0.45)).frame(height: 1)
            }

            GeometryReader { libraryGeo in
                let isWidescreenSidebar = libraryGeo.size.width >= (DeckMetrics.widescreenBreakpoint - 32)
                let preferredSidebarW = min(Self.maxSidebarWidth, max(Self.minSidebarWidth, (libraryGeo.size.width * 0.19).rounded()))
                let sidebarW = min(preferredSidebarW, max(188, libraryGeo.size.width - 176))
                let sidebarH = max(200, libraryGeo.size.height)
                let searchPopoverScale = min(1.85, max(1.0, libraryGeo.size.width / 1180.0))

                ZStack(alignment: .topLeading) {
                    if isWidescreenSidebar {
                        HStack(alignment: .top, spacing: 0) {
                            sidebarPanel(width: sidebarW, height: sidebarH, isFloatingOverlay: false)
                                .tutorialTarget(.digitalSidebar)
                                .transition(.move(edge: .leading).combined(with: .opacity))

                            // Machined vertical seam between sidebar and main bay
                            HStack(spacing: 0) {
                                Rectangle().fill(Color.black.opacity(0.18)).frame(width: 1)
                                Rectangle().fill(Color.white.opacity(0.45)).frame(width: 1)
                            }
                            .frame(maxHeight: .infinity)

                            mainBrowserContent
                                .tutorialTarget(.digitalAlbumBrowser)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            compactPlaylistNotchBar
                                .tutorialTarget(.digitalSidebar)
                                .padding(.horizontal, 8)
                                .padding(.top, 6)
                            mainBrowserContent
                                .tutorialTarget(.digitalAlbumBrowser)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        if isCompactPlaylistDrawerOpen {
                            Color.black.opacity(0.32)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        isCompactPlaylistDrawerOpen = false
                                    }
                                }
                                .transition(.opacity)

                            sidebarPanel(
                                width: min(Self.maxSidebarWidth, max(188, libraryGeo.size.width - 36)),
                                height: max(200, sidebarH - 30),
                                isFloatingOverlay: true
                            )
                            .padding(.top, 30)
                            .padding(.leading, 8)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .overlay(alignment: .topTrailing) {
                    if isSearchDropdownOpen && isSearchActive {
                        ZStack(alignment: .topTrailing) {
                            Color.black.opacity(0.001)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    dismissSearchDropdown()
                                }

                            searchDropdownPopover(scale: searchPopoverScale)
                                .padding(.trailing, 8)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }
                .onChange(of: isWidescreenSidebar) { _, nowWide in
                    if nowWide && isCompactPlaylistDrawerOpen {
                        isCompactPlaylistDrawerOpen = false
                    }
                }
                .onChange(of: sidebarDestination) { _, _ in
                    if isCompactPlaylistDrawerOpen && !isInlineCreatingPlaylist {
                        withAnimation(.easeOut(duration: 0.18)) {
                            isCompactPlaylistDrawerOpen = false
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .zIndex(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            BrushedAluminumSurface(cornerRadius: 0, isDarkAnodized: false, isChristmasTheme: christmasThemeEnabled)
                .ignoresSafeArea()
        }
        .environment(\.christmasThemeEnabled, christmasThemeEnabled)
        .onAppear {
            refreshCombinedCatalog()
            navidrome.registerIfConfigured(on: digitalEngine)
        }
        .onDisappear {
            catalogRefreshTask?.cancel()
            catalogRefreshTask = nil
        }
        .onChange(of: localLibrary.albums) { _, _ in
            scheduleCatalogRefresh()
        }
        .onChange(of: localLibrary.tracks) { _, _ in
            scheduleCatalogRefresh()
        }
        .onChange(of: navidrome.albums) { _, _ in
            scheduleCatalogRefresh()
        }
        .onChange(of: navidrome.allSyncedTracks) { _, _ in
            scheduleCatalogRefresh()
        }
        .onChange(of: navidrome.albumStatsByID) { _, _ in
            scheduleCatalogRefresh()
        }
        .onChange(of: navidrome.trackStatsByID) { _, _ in
            scheduleCatalogRefresh()
        }
        .onChange(of: albumSortOptionRaw) { _, _ in
            refreshCombinedCatalog()
        }
        .onChange(of: albumSortReversed) { _, _ in
            refreshCombinedCatalog()
        }
        .onChange(of: trackSortOptionRaw) { _, _ in
            refreshCombinedCatalog()
        }
        .onChange(of: trackSortReversed) { _, _ in
            refreshCombinedCatalog()
        }
        .task {
            await navidrome.reconnectIfSaved(engine: digitalEngine)
        }
        .onChange(of: searchQuery) { _, newValue in
            let hasText = !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            withAnimation(.easeOut(duration: 0.16)) {
                isSearchDropdownOpen = hasText
            }
            if navidrome.isConnected {
                navidrome.performSearch(query: newValue)
            }
        }
        .onChange(of: isSearchFieldFocused) { _, focused in
            if focused && isSearchActive && !isSearchDropdownOpen {
                withAnimation(.easeOut(duration: 0.16)) {
                    isSearchDropdownOpen = true
                }
            }
        }
        .onExitCommand {
            if isSearchDropdownOpen {
                dismissSearchDropdown()
            }
        }
        .onReceive(activeTrackPublisher) { identity in
            activePlayingTrackID = identity.trackID
            activePlayingAlbumID = identity.albumID
        }
        .task(id: activePlayingAlbumID) {
            if let track = digitalEngine.currentTrack, case .navidrome = track.source {
                await navidrome.enrichAlbumIfNeeded(albumID: track.albumID)
            } else if let track = digitalEngine.currentTrack,
                      let album = localLibrary.album(withID: track.albumID) {
                await localLibrary.loadAlbumArtwork(album, playing: true)
                if let enriched = localLibrary.album(withID: album.id) {
                    digitalEngine.applyEnrichedAlbumMetadata(enriched)
                }
            }
        }
        .sheet(item: $coverPickerAlbum) { albumToPick in
            coverPickerSheetContent(for: albumToPick)
        }
        .alert("New Playlist", isPresented: $showNewPlaylistAlert) {
            TextField("Playlist name", text: $alertNewPlaylistName)
            Button("Create") {
                let created = playlistManager.createPlaylist(
                    name: alertNewPlaylistName,
                    initialTracks: pendingPlaylistTracks
                )
                pendingPlaylistTracks = []
                alertNewPlaylistName = ""
                sidebarDestination = .playlist(created.id)
            }
            Button("Cancel", role: .cancel) {
                pendingPlaylistTracks = []
                alertNewPlaylistName = ""
            }
        } message: {
            if pendingPlaylistTracks.isEmpty {
                Text("Enter a name for the new playlist.")
            } else {
                Text("Create a playlist with \(pendingPlaylistTracks.count) track\(pendingPlaylistTracks.count == 1 ? "" : "s").")
            }
        }
        .alert(
            "Rename Playlist",
            isPresented: Binding(
                get: { renamingPlaylistID != nil },
                set: { if !$0 { renamingPlaylistID = nil } }
            )
        ) {
            TextField("Playlist name", text: $renamePlaylistName)
            Button("Save") {
                if let id = renamingPlaylistID {
                    playlistManager.renamePlaylist(id: id, to: renamePlaylistName)
                }
                renamingPlaylistID = nil
                renamePlaylistName = ""
            }
            Button("Cancel", role: .cancel) {
                renamingPlaylistID = nil
                renamePlaylistName = ""
            }
        }
    }

    @ViewBuilder
    private func coverPickerSheetContent(for albumToPick: DigitalAlbum) -> some View {
        let shouldSaveToArchive: Bool = {
            if case .navidrome = albumToPick.source {
                return navidrome.shouldCacheMetadataToDisk
            }
            return true
        }()
        let revertAction: (() async throws -> Void)? = {
            if case .navidrome = albumToPick.source {
                return {
                    _ = try await navidrome.revertToOriginalNavidromeData(for: albumToPick)
                }
            }
            return nil
        }()

        CoverArtPickerSheet(
            album: albumToPick,
            saveToArchive: shouldSaveToArchive,
            onApply: { mbResult, updateMetadata in
                switch albumToPick.source {
                case .navidrome:
                    navidrome.applyManualMusicBrainzResult(
                        mbResult,
                        onto: albumToPick,
                        updateMetadata: updateMetadata
                    )
                case .local:
                    let updated = localLibrary.applyCustomMusicBrainzResult(
                        mbResult,
                        onto: albumToPick,
                        updateMetadata: updateMetadata
                    )
                    if selectedLocalAlbum?.id == albumToPick.id {
                        selectedLocalAlbum = updated
                    }
                }
            },
            onUseOriginalNavidromeData: revertAction
        )
    }

    private var isSearchActive: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func reopenSearchDropdownIfNeeded() {
        isSearchFieldFocused = true
        if isSearchActive {
            withAnimation(.easeOut(duration: 0.16)) {
                isSearchDropdownOpen = true
            }
        }
    }

    private func dismissSearchDropdown() {
        withAnimation(.easeOut(duration: 0.14)) {
            isSearchDropdownOpen = false
        }
        isSearchFieldFocused = false
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    // MARK: - Compact Playlist Notch & Resizable Left Sidebar (Brushed Aluminum & Recessed LCD)

    private var compactPlaylistNotchBar: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.20)) {
                    isCompactPlaylistDrawerOpen.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isCompactPlaylistDrawerOpen ? "chevron.left" : "music.note.list")
                        .font(.system(size: 10.5, weight: .bold))
                    Text("Playlists")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                }
                .foregroundStyle(christmasThemeEnabled ? Color.white.opacity(0.94) : Color(white: 0.16))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background {
                    BrushedAluminumSurface(
                        cornerRadius: 5,
                        isDarkAnodized: false,
                        shadowColor: .black.opacity(0.32),
                        shadowRadius: 3,
                        shadowY: 2,
                        isChristmasTheme: christmasThemeEnabled
                    )
                }
                .overlay {
                    if christmasThemeEnabled {
                        FittedButtonSnowCapView(
                            shape: RoundedRectangle(cornerRadius: 5).inset(by: 0.75),
                            height: 4.5,
                            seed: 52
                        )
                    }
                }
            }
            .buttonStyle(.plain)

            if case .playlist(let id) = sidebarDestination,
               let activePlaylist = playlistManager.playlist(withID: id) {
                Button {
                    sidebarDestination = .library
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 9, weight: .bold))
                        Text("All Music")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(Color.white.opacity(0.85))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 5))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)

                Text(activePlaylist.name)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.75))
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
    }

    private func sidebarPanel(
        width: CGFloat,
        height: CGFloat,
        isFloatingOverlay: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Inner recessed sage-green backlit digital LCD display
            VStack(alignment: .leading, spacing: 0) {
                // Top LCD instrument header strip
                HStack(spacing: 6) {
                    Text("PLAYLISTS")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .tracking(0.8)
                        .foregroundStyle(HiFiColors.lcdText)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(HiFiColors.lcdText.opacity(0.14), in: RoundedRectangle(cornerRadius: 2))
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text("\(playlistManager.playlists.count) LIST\(playlistManager.playlists.count == 1 ? "" : "S")")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(HiFiColors.lcdTextDim)
                        .monospacedDigit()
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 6)

                Rectangle()
                    .fill(HiFiColors.lcdText.opacity(0.14))
                    .frame(height: 1)
                    .padding(.horizontal, 8)

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 11) {
                        // Library root & smart sections
                        VStack(alignment: .leading, spacing: 4) {
                            Text("LIBRARY")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .tracking(0.9)
                                .foregroundStyle(HiFiColors.lcdTextDim)
                                .padding(.horizontal, 6)

                            sidebarDestinationButton(
                                title: "All Music",
                                icon: "square.grid.2x2",
                                badge: "\(totalAlbumCount)",
                                isSelected: sidebarDestination == .library
                            ) {
                                sidebarDestination = .library
                            }

                            sidebarDestinationButton(
                                title: "Downloaded",
                                icon: "arrow.down.circle.fill",
                                badge: "\(offlineDownloads.downloadedTrackCount)",
                                isSelected: sidebarDestination == .downloaded
                            ) {
                                sidebarDestination = .downloaded
                            }

                            let totalPlaysCount = navidrome.albumStatsByID.values.reduce(0) { $0 + $1.playCount }
                            sidebarDestinationButton(
                                title: "Play Stats",
                                icon: "chart.bar.fill",
                                badge: totalPlaysCount > 0 ? "\(totalPlaysCount)" : "0",
                                isSelected: sidebarDestination == .playStats
                            ) {
                                sidebarDestination = .playStats
                            }
                        }

                        Rectangle()
                            .fill(HiFiColors.lcdText.opacity(0.14))
                            .frame(height: 1)

                        // Playlists section
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text("PLAYLISTS")
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .tracking(0.9)
                                    .foregroundStyle(HiFiColors.lcdTextDim)

                                Spacer(minLength: 4)

                                Button {
                                    inlineNewPlaylistName = ""
                                    isInlineCreatingPlaylist = true
                                    isInlinePlaylistFieldFocused = true
                                } label: {
                                    Image(systemName: "plus")
                                        .font(.system(size: 10.5, weight: .bold))
                                        .foregroundStyle(HiFiColors.lcdText)
                                        .frame(width: 20, height: 18)
                                        .background(HiFiColors.lcdText.opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 3)
                                                .strokeBorder(HiFiColors.lcdText.opacity(0.24), lineWidth: 0.75)
                                        )
                                }
                                .buttonStyle(.plain)
                                .help("Create a new playlist")
                            }
                            .padding(.horizontal, 6)

                            if isInlineCreatingPlaylist {
                                HStack(spacing: 6) {
                                    Image(systemName: "music.note.list")
                                        .font(.system(size: 11))
                                        .foregroundStyle(HiFiColors.lcdText)
                                    TextField("Playlist name…", text: $inlineNewPlaylistName)
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                        .foregroundStyle(HiFiColors.lcdText)
                                        .focused($isInlinePlaylistFieldFocused)
                                        .onSubmit {
                                            commitInlinePlaylistCreation()
                                        }

                                    Button {
                                        isInlineCreatingPlaylist = false
                                        inlineNewPlaylistName = ""
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(HiFiColors.lcdTextDim)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(HiFiColors.lcdText.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4)
                                        .strokeBorder(HiFiColors.lcdText.opacity(0.35), lineWidth: 0.75)
                                )
                            }

                            if playlistManager.playlists.isEmpty && !isInlineCreatingPlaylist {
                                Text("No playlists yet. Click + or right-click any album or track.")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(HiFiColors.lcdTextDim)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 4)
                            } else {
                                ForEach(playlistManager.playlists) { playlist in
                                    let isSelected = sidebarDestination == .playlist(playlist.id)
                                    Button {
                                        sidebarDestination = .playlist(playlist.id)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: "music.note.list")
                                                .font(.system(size: 12, weight: .semibold))
                                                .frame(width: 16)
                                            Text(playlist.name)
                                                .font(.system(size: 12.5, weight: isSelected ? .bold : .medium, design: .monospaced))
                                                .lineLimit(1)
                                            Spacer(minLength: 4)
                                            Text("\(playlist.tracks.count)")
                                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(isSelected ? HiFiColors.lcdText : HiFiColors.lcdTextDim)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1.5)
                                                .background(
                                                    HiFiColors.lcdText.opacity(isSelected ? 0.14 : 0.07),
                                                    in: RoundedRectangle(cornerRadius: 3)
                                                )
                                                .monospacedDigit()
                                        }
                                        .foregroundStyle(isSelected ? HiFiColors.lcdText : HiFiColors.lcdText.opacity(0.85))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 6.5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 4)
                                                .fill(isSelected ? HiFiColors.lcdText.opacity(0.16) : HiFiColors.lcdText.opacity(0.04))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 4)
                                                .strokeBorder(isSelected ? HiFiColors.lcdText.opacity(0.32) : Color.clear, lineWidth: 0.75)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        if !playlist.tracks.isEmpty {
                                            Button {
                                                digitalEngine.loadQueue(playlist.tracks, startAt: 0, autoPlay: true)
                                            } label: {
                                                Label("Play Playlist", systemImage: "play.fill")
                                            }
                                            Divider()
                                        }
                                        Button {
                                            renamePlaylistName = playlist.name
                                            renamingPlaylistID = playlist.id
                                        } label: {
                                            Label("Rename…", systemImage: "pencil")
                                        }
                                        Button(role: .destructive) {
                                            deletePlaylistAndResetDestinationIfNeeded(playlist.id)
                                        } label: {
                                            Label("Delete Playlist", systemImage: "trash")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(8)
                }
                .environment(\.colorScheme, .light)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                ZStack {
                    SurfaceGradientView(
                        image: christmasThemeEnabled ? SurfaceGradientTexture.christmasLcd : SurfaceGradientTexture.lcd
                    )
                    ScanlineTileTexture.image
                        .resizable(resizingMode: .tile)
                        .opacity(0.55)
                        .allowsHitTesting(false)
                }
            }
            .iTunesRecessedBevel(RoundedRectangle(cornerRadius: 4))
            .christmasSnowCap(christmasThemeEnabled, height: 8, cornerRadius: 4, seed: 53, horizontalInset: 2, topOffset: -2)
            .padding(9)
        }
        .frame(width: width, height: height)
        .background {
            if isFloatingOverlay {
                BrushedAluminumSurface(
                    cornerRadius: 7,
                    isDarkAnodized: false,
                    shadowColor: .black.opacity(0.45),
                    shadowRadius: 10,
                    shadowY: 6,
                    isChristmasTheme: christmasThemeEnabled
                )
            }
        }
        .christmasSnowCap(isFloatingOverlay && christmasThemeEnabled, height: 9, cornerRadius: 7, seed: 54, horizontalInset: 2, topOffset: -2.5)
    }

    private func commitInlinePlaylistCreation() {
        let trimmed = inlineNewPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isInlineCreatingPlaylist = false
            inlineNewPlaylistName = ""
            return
        }
        let created = playlistManager.createPlaylist(name: trimmed)
        sidebarDestination = .playlist(created.id)
        isInlineCreatingPlaylist = false
        inlineNewPlaylistName = ""
    }

    private func deletePlaylistAndResetDestinationIfNeeded(_ id: UUID) {
        if sidebarDestination == .playlist(id) {
            sidebarDestination = .library
        }
        playlistManager.deletePlaylist(id: id)
    }

    // MARK: - Unified Digital Library Browser

    @ViewBuilder
    private func sidebarDestinationButton(
        title: String,
        icon: String,
        badge: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .bold : .medium, design: .monospaced))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(badge)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isSelected ? HiFiColors.lcdText : HiFiColors.lcdTextDim)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        HiFiColors.lcdText.opacity(isSelected ? 0.14 : 0.07),
                        in: RoundedRectangle(cornerRadius: 3)
                    )
                    .monospacedDigit()
            }
            .foregroundStyle(isSelected ? HiFiColors.lcdText : HiFiColors.lcdText.opacity(0.85))
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(isSelected ? HiFiColors.lcdText.opacity(0.16) : HiFiColors.lcdText.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(
                        isSelected ? HiFiColors.lcdText.opacity(0.32) : Color.clear,
                        lineWidth: 0.75
                    )
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var mainBrowserContent: some View {
        switch sidebarDestination {
        case .library:
            unifiedLibraryContent
        case .downloaded:
            downloadedLibraryView
        case .playStats:
            playStatsView
        case .playlist(let playlistID):
            if let playlist = playlistManager.playlist(withID: playlistID) {
                playlistDetailView(playlist)
            } else {
                unifiedLibraryContent
            }
        }
    }

    // MARK: - Downloaded Offline Library View

    private var downloadedLibraryView: some View {
        let albums = offlineDownloads.downloadedAlbums
        let formattedTotalSize = ByteCountFormatter.string(
            fromByteCount: offlineDownloads.totalDownloadedBytes,
            countStyle: .file
        )
        let bayStatus = "\(albums.count) \(albums.count == 1 ? "ALBUM" : "ALBUMS") · \(offlineDownloads.downloadedTrackCount) \(offlineDownloads.downloadedTrackCount == 1 ? "TRACK" : "TRACKS") · \(formattedTotalSize.uppercased())"
        let sampleTracks: [DigitalTrack] = Array(
            albums.prefix(4).compactMap { offlineDownloads.downloadedTracks(forAlbumID: $0.id).first }
        )

        return lcdBayContainer(
            bayStatus: bayStatus
        ) {
            HStack(spacing: 8) {
                aluminumEtchedLabel("OFFLINE")

                if offlineDownloads.downloadedTrackCount > 0 {
                    Button {
                        let allTracks = albums.flatMap { summary in
                            offlineDownloads.downloadedTracks(forAlbumID: summary.id)
                        }
                        if !allTracks.isEmpty {
                            digitalEngine.loadQueue(allTracks, startAt: 0, autoPlay: true)
                        }
                    } label: {
                        Label("Play All", systemImage: "play.fill")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(
                        DigitalGlassButtonStyle(
                            selected: true,
                            height: 22,
                            horizontalPadding: 9,
                            fontSize: 11,
                            darkSocket: false
                        )
                    )
                    .controlSize(.small)

                    Button(role: .destructive) {
                        showClearAllDownloadsConfirm = true
                    } label: {
                        Label("Remove All", systemImage: "trash")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(
                        DigitalGlassButtonStyle(
                            height: 22,
                            horizontalPadding: 9,
                            fontSize: 11,
                            darkSocket: false
                        )
                    )
                    .controlSize(.small)
                    .confirmationDialog(
                        "Remove all offline downloads?",
                        isPresented: $showClearAllDownloadsConfirm,
                        titleVisibility: .visible
                    ) {
                        Button("Remove All Downloads", role: .destructive) {
                            offlineDownloads.removeAllDownloads()
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This deletes all \(offlineDownloads.downloadedTrackCount) downloaded songs (\(formattedTotalSize)) from this Mac. Your Navidrome library is unaffected.")
                    }
                }

                Spacer(minLength: 4)

                aluminumRecessedBadge("\(albums.count) \(albums.count == 1 ? "ALBUM" : "ALBUMS") · \(formattedTotalSize)")
            }
        } lcdContent: {
            VStack(spacing: 0) {
                lcdBayHeaderBanner(
                    title: "Downloaded Music",
                    subtitle: "\(albums.count) album\(albums.count == 1 ? "" : "s") · \(offlineDownloads.downloadedTrackCount) track\(offlineDownloads.downloadedTrackCount == 1 ? "" : "s") · \(formattedTotalSize)"
                ) {
                    playlistMosaicArtwork(tracks: sampleTracks, tileSize: 56, emptyIcon: "arrow.down.circle")
                }

                Rectangle()
                    .fill(HiFiColors.lcdText.opacity(0.16))
                    .frame(height: 1)

                if albums.isEmpty {
                    lcdEmptyState(
                        icon: "arrow.down.circle",
                        title: "No Offline Downloads Yet",
                        subtitle: "Click the download button on any Navidrome song or album to store it locally on this Mac for offline playback."
                    )
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(albums) { albumSummary in
                                downloadedAlbumCard(albumSummary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 10)
                        .padding(.bottom, 32)
                    }
                }
            }
        }
    }

    private func downloadedAlbumCard(_ summary: DownloadedAlbumSummary) -> some View {
        let playableTracks = offlineDownloads.downloadedTracks(forAlbumID: summary.id)
        let sizeText = ByteCountFormatter.string(fromByteCount: summary.totalBytes, countStyle: .file)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                NavidromeArtworkThumbnail(
                    albumID: summary.id,
                    coverArtID: summary.coverArtID,
                    customImage: navidrome.albumFrontCovers[summary.id],
                    isEnriched: navidrome.enrichedAlbumIDs.contains(summary.id),
                    coverRevision: navidrome.coverRevisionByAlbumID[summary.id, default: 0],
                    isConnected: navidrome.isConnected,
                    navidrome: navidrome,
                    size: 56
                )
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(HiFiColors.lcdText.opacity(0.24), lineWidth: 0.75)
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(summary.albumTitle)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(HiFiColors.lcdText)
                        .lineLimit(1)
                    Text("\(summary.albumArtist) · \(summary.trackCount) song\(summary.trackCount == 1 ? "" : "s") · \(sizeText)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(HiFiColors.lcdTextDim)
                        .lineLimit(1)
                }

                Spacer()

                if !playableTracks.isEmpty {
                    Button {
                        digitalEngine.loadQueue(playableTracks, startAt: 0, autoPlay: true)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                    }
                    .buttonStyle(LCDPillButtonStyle(isSelected: true))
                    .controlSize(.small)
                }

                Button(role: .destructive) {
                    navidrome.removeAlbumDownload(summary.id)
                } label: {
                    Label("Remove", systemImage: "trash")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                }
                .buttonStyle(LCDPillButtonStyle())
                .controlSize(.small)
                .help("Delete this album's offline files from Mac")
            }

            let currentPlaylistSignature = playlistManager.playlists.map { "\($0.id)|\($0.name)" }
            let currentPlaylistTargets = playlistManager.playlists.map { DigitalPlaylistMenuTarget(id: $0.id, name: $0.name) }
            let isServerConnected = navidrome.isConnected
            let hydratedTracks = playableTracks.map { liveStatsTrack($0) }
            VStack(spacing: 4) {
                ForEach(Array(hydratedTracks.enumerated()), id: \.element.id) { idx, track in
                    trackRowView(
                        track: track,
                        index: idx,
                        allTracks: hydratedTracks,
                        playlistSignature: currentPlaylistSignature,
                        playlistTargets: currentPlaylistTargets,
                        isConnected: isServerConnected,
                        applyLiveStats: false,
                        useLCDStyle: true,
                        showSourceBadge: true,
                        useAlbumSubtitle: false
                    )
                }
            }
        }
        .padding(12)
        .background(HiFiColors.lcdText.opacity(0.055), in: RoundedRectangle(cornerRadius: 5))
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(HiFiColors.lcdText.opacity(0.18), lineWidth: 0.75)
        )
    }

    // MARK: - Navidrome Play Stats View

    private var playStatsView: some View {
        let statsTracks = resolvedStatsTracks()
        let statsAlbums = navidrome.albums.map { album -> DigitalAlbum in
            guard let stats = navidrome.albumStatsByID[album.id] else { return album }
            return album.withPlaybackStats(
                playCount: stats.playCount,
                lastPlayed: stats.lastPlayed,
                userRating: stats.userRating,
                isStarred: stats.isStarred
            )
        }
        let totalPlays = max(
            statsTracks.reduce(0) { $0 + $1.playCount },
            statsAlbums.reduce(0) { $0 + $1.playCount }
        )
        let ratedSongsCount = statsTracks.filter { $0.userRating > 0 }.count
        let syncNote = navidrome.lastStatsSyncDate.map {
            " · SYNCED \(RelativeDateTimeFormatter().localizedString(for: $0, relativeTo: Date()).uppercased())"
        } ?? ""

        return lcdBayContainer(
            bayStatus: "\(totalPlays) PLAY\(totalPlays == 1 ? "" : "S") · \(ratedSongsCount) RATED\(syncNote)"
        ) {
            HStack(spacing: 8) {
                aluminumEtchedLabel("STATS")

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(PlayStatsTab.allCases) { tab in
                            Button {
                                playStatsTab = tab
                            } label: {
                                Text(tab.rawValue)
                                    .font(.system(size: 11, weight: playStatsTab == tab ? .semibold : .medium))
                            }
                            .buttonStyle(
                                DigitalGlassButtonStyle(
                                    selected: playStatsTab == tab,
                                    height: 22,
                                    horizontalPadding: 9,
                                    fontSize: 11,
                                    darkSocket: false
                                )
                            )
                            .controlSize(.small)
                        }
                    }
                }

                if navidrome.isConnected {
                    Button {
                        Task { await navidrome.syncLibraryStats(showProgress: true) }
                    } label: {
                        HStack(spacing: 4) {
                            if navidrome.isSyncingStats {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            Text(navidrome.isSyncingStats ? "Syncing…" : "Sync Now")
                                .font(.system(size: 11, weight: .semibold))
                        }
                    }
                    .buttonStyle(
                        DigitalGlassButtonStyle(
                            selected: true,
                            height: 22,
                            horizontalPadding: 9,
                            fontSize: 11,
                            darkSocket: false
                        )
                    )
                    .controlSize(.small)
                    .disabled(navidrome.isSyncingStats)
                }

                aluminumRecessedBadge("\(totalPlays) PLAY\(totalPlays == 1 ? "" : "S")")
            }
        } lcdContent: {
            VStack(spacing: 0) {
                playStatsTabBody(tracks: statsTracks, albums: statsAlbums)
            }
        }
    }

    @ViewBuilder
    private func playStatsTabBody(tracks: [DigitalTrack], albums: [DigitalAlbum]) -> some View {
        let totalPlays = max(
            tracks.reduce(0) { $0 + $1.playCount },
            albums.reduce(0) { $0 + $1.playCount }
        )
        let ratedCount = tracks.filter { $0.userRating > 0 }.count
        let syncNote = navidrome.lastStatsSyncDate.map {
            " · Synced \(RelativeDateTimeFormatter().localizedString(for: $0, relativeTo: Date()))"
        } ?? ""

        switch playStatsTab {
        case .topSongs:
            let played = tracks
                .filter { $0.playCount > 0 }
                .sorted {
                    if $0.playCount != $1.playCount { return $0.playCount > $1.playCount }
                    return ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast)
                }
            lcdBayHeaderBanner(
                title: playStatsTab.rawValue,
                subtitle: "\(played.count) played song\(played.count == 1 ? "" : "s") · \(totalPlays) total play\(totalPlays == 1 ? "" : "s")\(syncNote)"
            ) {
                playlistMosaicArtwork(tracks: played, tileSize: 56, emptyIcon: "chart.bar.xaxis")
            }
            Rectangle()
                .fill(HiFiColors.lcdText.opacity(0.16))
                .frame(height: 1)

            if played.isEmpty {
                statsEmptyPlaceholder(message: navidrome.isConnected ? "No song play counts recorded on Navidrome yet." : "Connect to Navidrome to sync song play counts.")
            } else {
                trackLCDColumnHeader(rankWidth: 34)
                Rectangle()
                    .fill(HiFiColors.lcdText.opacity(0.16))
                    .frame(height: 1)
                virtualTrackTableView(tracks: played, showRankNumbers: true, bottomInset: 24, useLCDStyle: true)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
            }

        case .topAlbums:
            let playedAlbums = albums
                .filter { $0.playCount > 0 }
                .sorted {
                    if $0.playCount != $1.playCount { return $0.playCount > $1.playCount }
                    return ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast)
                }
            lcdBayHeaderBanner(
                title: playStatsTab.rawValue,
                subtitle: "\(playedAlbums.count) played album\(playedAlbums.count == 1 ? "" : "s") · \(totalPlays) total play\(totalPlays == 1 ? "" : "s")\(syncNote)"
            ) {
                albumMosaicArtwork(albums: playedAlbums, tileSize: 56, emptyIcon: "chart.bar.xaxis")
            }
            Rectangle()
                .fill(HiFiColors.lcdText.opacity(0.16))
                .frame(height: 1)

            if playedAlbums.isEmpty {
                statsEmptyPlaceholder(message: navidrome.isConnected ? "No album or single play counts recorded yet." : "Connect to Navidrome to sync album play counts.")
            } else {
                statsAlbumLCDColumnHeader
                Rectangle()
                    .fill(HiFiColors.lcdText.opacity(0.16))
                    .frame(height: 1)
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(Array(playedAlbums.enumerated()), id: \.element.id) { idx, album in
                            statsAlbumRow(album: album, rank: idx + 1)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .padding(.bottom, 24)
                }
            }

        case .recentlyPlayed:
            let recent = tracks
                .filter { $0.lastPlayed != nil }
                .sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }
            lcdBayHeaderBanner(
                title: playStatsTab.rawValue,
                subtitle: "\(recent.count) recent track\(recent.count == 1 ? "" : "s")\(syncNote)"
            ) {
                playlistMosaicArtwork(tracks: recent, tileSize: 56, emptyIcon: "clock.arrow.circlepath")
            }
            Rectangle()
                .fill(HiFiColors.lcdText.opacity(0.16))
                .frame(height: 1)

            if recent.isEmpty {
                statsEmptyPlaceholder(message: "No recent Navidrome playback timestamps available yet.")
            } else {
                trackLCDColumnHeader
                Rectangle()
                    .fill(HiFiColors.lcdText.opacity(0.16))
                    .frame(height: 1)
                virtualTrackTableView(tracks: recent, bottomInset: 24, useLCDStyle: true)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
            }

        case .topRated:
            let rated = tracks
                .filter { $0.userRating > 0 }
                .sorted {
                    if $0.userRating != $1.userRating { return $0.userRating > $1.userRating }
                    return $0.playCount > $1.playCount
                }
            lcdBayHeaderBanner(
                title: playStatsTab.rawValue,
                subtitle: "\(ratedCount) rated track\(ratedCount == 1 ? "" : "s")\(syncNote)"
            ) {
                playlistMosaicArtwork(tracks: rated, tileSize: 56, emptyIcon: "star.fill")
            }
            Rectangle()
                .fill(HiFiColors.lcdText.opacity(0.16))
                .frame(height: 1)

            if rated.isEmpty {
                statsEmptyPlaceholder(message: "Click stars (1–5) on any song or album to rate it and sync with Navidrome.")
            } else {
                trackLCDColumnHeader
                Rectangle()
                    .fill(HiFiColors.lcdText.opacity(0.16))
                    .frame(height: 1)
                virtualTrackTableView(tracks: rated, bottomInset: 24, useLCDStyle: true)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
            }
        }
    }

    private func statsEmptyPlaceholder(message: String) -> some View {
        lcdEmptyState(
            icon: "chart.bar.xaxis",
            title: "Listening History & Ratings",
            subtitle: message
        )
    }

    private var statsAlbumLCDColumnHeader: some View {
        HStack(spacing: 10) {
            Text("#")
                .frame(width: 34, alignment: .trailing)
            Color.clear
                .frame(width: 52, height: 1)
            Text("ALBUM / ARTIST · TRACKS")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("RATE")
                .frame(width: 72, alignment: .center)
            Text("PLAYS")
                .frame(width: 72, alignment: .trailing)
            Color.clear
                .frame(width: 28, height: 1)
        }
        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
        .tracking(0.7)
        .foregroundStyle(HiFiColors.lcdTextDim)
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .background(HiFiColors.lcdText.opacity(0.05))
    }

    private func statsAlbumRow(album: DigitalAlbum, rank: Int) -> some View {
        HStack(spacing: 10) {
            Text("#\(rank)")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(HiFiColors.lcdTextDim)
                .frame(width: 34, alignment: .trailing)

            NavidromeArtworkThumbnail(
                albumID: album.id,
                coverArtID: album.coverArtID,
                customImage: navidrome.albumFrontCovers[album.id],
                isEnriched: navidrome.enrichedAlbumIDs.contains(album.id),
                coverRevision: navidrome.coverRevisionByAlbumID[album.id, default: 0],
                isConnected: navidrome.isConnected,
                navidrome: navidrome,
                size: 52
            )
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(HiFiColors.lcdText.opacity(0.22), lineWidth: 0.75)
            )

            VStack(alignment: .leading, spacing: 2.5) {
                Text(album.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(HiFiColors.lcdText)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(album.artist)
                        .lineLimit(1)
                    Text("·")
                    Text("\(album.trackCount) track\(album.trackCount == 1 ? "" : "s")")
                    if let lastPlayed = album.lastPlayed {
                        Text("·")
                        Text(RelativeDateTimeFormatter().localizedString(for: lastPlayed, relativeTo: Date()))
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(HiFiColors.lcdTextDim)
            }

            Spacer()

            StarRatingView(rating: album.userRating, compact: true, onLCD: true) { newRating in
                navidrome.setRating(newRating, forAlbum: album)
            }
            .frame(width: 72)

            Text("\(album.playCount) play\(album.playCount == 1 ? "" : "s")")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(HiFiColors.lcdText)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(HiFiColors.lcdText.opacity(0.10), in: RoundedRectangle(cornerRadius: 3))
                .monospacedDigit()
                .frame(minWidth: 72, alignment: .trailing)

            Button {
                sidebarDestination = .library
                browseLayout = .albums
                Task {
                    let tracks = await resolveTracksForAlbum(album)
                    if !tracks.isEmpty {
                        digitalEngine.loadQueue(tracks, startAt: 0, autoPlay: true)
                    }
                }
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(HiFiColors.lcdText)
                    .frame(width: 28, height: 28)
                    .background(HiFiColors.lcdText.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(HiFiColors.lcdText.opacity(0.20), lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)
            .help("Play album")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(HiFiColors.lcdText.opacity(0.045), in: RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(HiFiColors.lcdText.opacity(0.10), lineWidth: 0.5)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            sidebarDestination = .library
            browseLayout = .albums
            Task { @MainActor in
                navidrome.selectedAlbum = album
                await navidrome.loadAlbumDetails(album)
                pendingAlbumScroll = PendingAlbumScroll(albumID: album.id, nonce: UUID())
            }
        }
    }

    private func resolvedStatsTracks() -> [DigitalTrack] {
        var byID: [String: DigitalTrack] = [:]
        for track in navidrome.allSyncedTracks {
            byID[track.id] = liveStatsTrack(track)
        }
        for summary in offlineDownloads.downloadedAlbums {
            for trk in offlineDownloads.downloadedTracks(forAlbumID: summary.id) {
                if byID[trk.id] == nil {
                    byID[trk.id] = liveStatsTrack(trk)
                }
            }
        }
        return Array(byID.values)
    }

    private func liveStatsTrack(_ track: DigitalTrack) -> DigitalTrack {
        guard case .navidrome = track.source, let stats = navidrome.trackStatsByID[track.id] else {
            return track
        }
        let targetRating = max(0, min(5, stats.userRating))
        let targetPlayCount = max(0, stats.playCount)
        let targetLastPlayed = stats.lastPlayed ?? track.lastPlayed
        if track.playCount == targetPlayCount,
           track.lastPlayed == targetLastPlayed,
           track.userRating == targetRating,
           track.isStarred == stats.isStarred {
            return track
        }
        return track.withPlaybackStats(
            playCount: stats.playCount,
            lastPlayed: stats.lastPlayed,
            userRating: stats.userRating,
            isStarred: stats.isStarred
        )
    }

    @ViewBuilder
    private var unifiedLibraryContent: some View {
        if isCatalogEmpty {
            if navidrome.isConnecting || navidrome.isLoadingCatalog || localLibrary.isScanning {
                lcdBayContainer(
                    bayStatus: "LOADING DIGITAL LIBRARY"
                ) {
                    HStack {
                        aluminumEtchedLabel("LIBRARY")
                        Spacer()
                    }
                } lcdContent: {
                    ProgressView("Loading digital library…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                emptyLibraryView
            }
        } else if browseLayout == .albums {
            let albums = combinedAlbums
            let tracksCount = combinedTracks.count
            lcdBayContainer(
                bayStatus: "\(albums.count) \(albums.count == 1 ? "ALBUM" : "ALBUMS") · \(tracksCount) \(tracksCount == 1 ? "TRACK" : "TRACKS")"
            ) {
                albumSortBar
            } lcdContent: {
                albumGridView(albums: albums)
            }
        } else {
            trackBayView(tracks: combinedTracks)
        }
    }

    private func trackBayView(tracks: [DigitalTrack]) -> some View {
        let totalDuration = hasInitializedCatalogCache
            ? cachedCombinedTracksDuration
            : tracks.reduce(0.0) { $0 + max(0, $1.duration) }
        return lcdBayContainer(
            bayStatus: "\(tracks.count) \(tracks.count == 1 ? "TRACK" : "TRACKS") · \(formatPlaylistDuration(totalDuration).uppercased())"
        ) {
            trackSortBar
        } lcdContent: {
            VStack(spacing: 0) {
                trackLCDColumnHeader
                Rectangle()
                    .fill(HiFiColors.lcdText.opacity(0.16))
                    .frame(height: 1)

                virtualTrackTableView(tracks: tracks, bottomInset: 24, useLCDStyle: true)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder
    private func lcdBayHeaderBanner<Artwork: View>(
        title: String,
        subtitle: String,
        @ViewBuilder artwork: () -> Artwork
    ) -> some View {
        HStack(spacing: 12) {
            artwork()

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(HiFiColors.lcdText)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(HiFiColors.lcdTextDim)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(HiFiColors.lcdText.opacity(0.05))
    }

    @ViewBuilder
    private func lcdBayContainer<TopBar: View, LCDContent: View>(
        bayStatus: String,
        @ViewBuilder topBar: () -> TopBar,
        @ViewBuilder lcdContent: () -> LCDContent
    ) -> some View {
        VStack(spacing: 0) {
            topBar()
                .padding(.horizontal, 11)
                .padding(.top, 9)
                .padding(.bottom, 7)

            lcdContent()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    ZStack {
                        SurfaceGradientView(
                            image: christmasThemeEnabled ? SurfaceGradientTexture.christmasLcd : SurfaceGradientTexture.lcd
                        )
                        ScanlineTileTexture.image
                            .resizable(resizingMode: .tile)
                            .opacity(0.55)
                            .allowsHitTesting(false)
                    }
                }
                .iTunesRecessedBevel(RoundedRectangle(cornerRadius: 4))
                .christmasSnowCap(christmasThemeEnabled, height: 8.5, cornerRadius: 4, seed: 55, horizontalInset: 2, topOffset: -2)
                .padding(.horizontal, 9)

            // Etched brushed aluminum bottom bezel matching sidebarPanel
            HStack(spacing: 8) {
                Spacer(minLength: 0)

                Text(bayStatus)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(christmasThemeEnabled ? Color.white.opacity(0.90) : Color(white: 0.36))
                    .shadow(
                        color: christmasThemeEnabled ? Color.black.opacity(0.35) : .white.opacity(0.55),
                        radius: 0,
                        y: 0.7
                    )
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.top, 5)
            .padding(.bottom, 7)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func aluminumEtchedLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
            .tracking(0.8)
            .foregroundStyle(christmasThemeEnabled ? Color.white.opacity(0.92) : Color(white: 0.30))
            .shadow(
                color: christmasThemeEnabled ? Color.black.opacity(0.35) : .white.opacity(0.55),
                radius: 0,
                y: 0.7
            )
            .lineLimit(1)
    }

    @ViewBuilder
    private func aluminumRecessedBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(HiFiColors.lcdText)
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                LinearGradient(
                    colors: [
                        christmasThemeEnabled ? HiFiColors.christmasLcdGlassTop : HiFiColors.lcdGlassTop,
                        christmasThemeEnabled ? HiFiColors.christmasLcdGlassBottom : HiFiColors.lcdGlassBottom
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                in: RoundedRectangle(cornerRadius: 3)
            )
            .iTunesRecessedBevel(RoundedRectangle(cornerRadius: 3))
    }

    @ViewBuilder
    private func lcdEmptyState<ActionContent: View>(
        icon: String,
        title: String,
        subtitle: String,
        @ViewBuilder action: () -> ActionContent = { EmptyView() }
    ) -> some View {
        VStack(spacing: 10) {
            Spacer(minLength: 0)
            Image(systemName: icon)
                .font(.system(size: 32, weight: .medium))
                .foregroundStyle(HiFiColors.lcdTextDim)
            Text(title)
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .foregroundStyle(HiFiColors.lcdText)
            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(HiFiColors.lcdTextDim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            action()
                .padding(.top, 4)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 16)
    }

    private var trackLCDColumnHeader: some View {
        trackLCDColumnHeader(rankWidth: 30)
    }

    private func trackLCDColumnHeader(rankWidth: CGFloat) -> some View {
        HStack(spacing: 6) {
            Text("#")
                .frame(width: rankWidth, alignment: .trailing)
            Color.clear
                .frame(width: 46, height: 1)
            Text("TRACK / ARTIST · ALBUM")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("PLAYS")
                .frame(width: 54, alignment: .trailing)
            Text("SRC")
                .frame(width: 56, alignment: .center)
            Text("RATE")
                .frame(width: 70, alignment: .center)
            Text("DL")
                .frame(width: 24, alignment: .center)
            Text("TIME")
                .frame(width: 48, alignment: .trailing)
            Color.clear
                .frame(width: 24, height: 1)
        }
        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
        .tracking(0.7)
        .foregroundStyle(HiFiColors.lcdTextDim)
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .background(HiFiColors.lcdText.opacity(0.05))
    }

    private var albumSortBar: some View {
        catalogSortBar(
            itemCountLabel: "\(combinedAlbums.count) \(combinedAlbums.count == 1 ? "ALBUM" : "ALBUMS")",
            reversed: albumSortReversed,
            directionHelp: albumSortReversed ? albumSortOption.defaultReversedTitle : "Default Order",
            onAluminum: true,
            onToggleDirection: { albumSortReversed.toggle() }
        ) {
            ForEach(AlbumSortOption.allCases) { option in
                sortOptionButton(
                    title: option.title,
                    systemImage: option.systemImage,
                    isSelected: albumSortOption == option,
                    onAluminum: true
                ) {
                    if albumSortOption == option {
                        albumSortReversed.toggle()
                    } else {
                        albumSortOptionRaw = option.rawValue
                        albumSortReversed = false
                    }
                }
            }
        }
    }

    private var trackSortBar: some View {
        catalogSortBar(
            itemCountLabel: "\(combinedTracks.count) \(combinedTracks.count == 1 ? "TRACK" : "TRACKS")",
            reversed: trackSortReversed,
            directionHelp: trackSortReversed ? trackSortOption.defaultReversedTitle : "Default Order",
            onAluminum: true,
            onToggleDirection: { trackSortReversed.toggle() }
        ) {
            ForEach(TrackSortOption.allCases) { option in
                sortOptionButton(
                    title: option.title,
                    systemImage: option.systemImage,
                    isSelected: trackSortOption == option,
                    onAluminum: true
                ) {
                    if trackSortOption == option {
                        trackSortReversed.toggle()
                    } else {
                        trackSortOptionRaw = option.rawValue
                        trackSortReversed = false
                    }
                }
            }
        }
    }

    private func catalogSortBar<Options: View>(
        itemCountLabel: String,
        reversed: Bool,
        directionHelp: String,
        onAluminum: Bool = false,
        onToggleDirection: @escaping () -> Void,
        @ViewBuilder options: () -> Options
    ) -> some View {
        HStack(spacing: 8) {
            if onAluminum {
                Text("SORT")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(christmasThemeEnabled ? Color.white.opacity(0.92) : Color(white: 0.30))
                    .shadow(
                        color: christmasThemeEnabled ? Color.black.opacity(0.35) : .white.opacity(0.55),
                        radius: 0,
                        y: 0.7
                    )
            } else {
                Text("SORT")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    options()
                }
            }

            Button(action: onToggleDirection) {
                HStack(spacing: 4) {
                    Image(systemName: reversed ? "arrow.up" : "arrow.down")
                        .font(.system(size: 10, weight: .bold))
                    Text(directionHelp)
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            .buttonStyle(
                DigitalGlassButtonStyle(
                    selected: reversed,
                    height: onAluminum ? 22 : nil,
                    horizontalPadding: onAluminum ? 9 : nil,
                    fontSize: onAluminum ? 11 : 12,
                    darkSocket: !onAluminum
                )
            )
            .controlSize(.small)
            .help("Reverse sort order")

            if onAluminum {
                Text(itemCountLabel)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(HiFiColors.lcdText)
                    .monospacedDigit()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        LinearGradient(
                            colors: [
                                christmasThemeEnabled ? HiFiColors.christmasLcdGlassTop : HiFiColors.lcdGlassTop,
                                christmasThemeEnabled ? HiFiColors.christmasLcdGlassBottom : HiFiColors.lcdGlassBottom
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        in: RoundedRectangle(cornerRadius: 3)
                    )
                    .iTunesRecessedBevel(RoundedRectangle(cornerRadius: 3))
            } else {
                Text(itemCountLabel)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.48))
            }
        }
    }

    private func sortOptionButton(
        title: String,
        systemImage: String,
        isSelected: Bool,
        onAluminum: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
            }
        }
        .buttonStyle(
            DigitalGlassButtonStyle(
                selected: isSelected,
                height: onAluminum ? 22 : nil,
                horizontalPadding: onAluminum ? 9 : nil,
                fontSize: onAluminum ? 11 : 12,
                darkSocket: !onAluminum
            )
        )
        .controlSize(.small)
    }

    private func playlistDetailView(_ playlist: DigitalPlaylist) -> some View {
        let durationLabel = formatPlaylistDuration(playlist.totalDuration)
        return lcdBayContainer(
            bayStatus: "\(playlist.name.uppercased()) · \(playlist.tracks.count) \(playlist.tracks.count == 1 ? "TRACK" : "TRACKS")"
        ) {
            HStack(spacing: 8) {
                aluminumEtchedLabel("PLAYLIST")

                Button {
                    digitalEngine.loadQueue(playlist.tracks, startAt: 0, autoPlay: true)
                } label: {
                    Label("Play", systemImage: "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(
                    DigitalGlassButtonStyle(
                        selected: true,
                        height: 22,
                        horizontalPadding: 9,
                        fontSize: 11,
                        darkSocket: false
                    )
                )
                .controlSize(.small)
                .disabled(playlist.tracks.isEmpty)

                Button {
                    digitalEngine.loadQueue(playlist.tracks.shuffled(), startAt: 0, autoPlay: true)
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(
                    DigitalGlassButtonStyle(
                        height: 22,
                        horizontalPadding: 9,
                        fontSize: 11,
                        darkSocket: false
                    )
                )
                .controlSize(.small)
                .disabled(playlist.tracks.isEmpty)

                Button {
                    renamePlaylistName = playlist.name
                    renamingPlaylistID = playlist.id
                } label: {
                    Label("Rename", systemImage: "pencil")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(
                    DigitalGlassButtonStyle(
                        height: 22,
                        horizontalPadding: 9,
                        fontSize: 11,
                        darkSocket: false
                    )
                )
                .controlSize(.small)

                Button(role: .destructive) {
                    deletePlaylistAndResetDestinationIfNeeded(playlist.id)
                } label: {
                    Label("Delete", systemImage: "trash")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(
                    DigitalGlassButtonStyle(
                        height: 22,
                        horizontalPadding: 9,
                        fontSize: 11,
                        darkSocket: false
                    )
                )
                .controlSize(.small)

                Spacer(minLength: 4)

                aluminumRecessedBadge("\(playlist.tracks.count) \(playlist.tracks.count == 1 ? "TRACK" : "TRACKS") · \(durationLabel.uppercased())")
            }
        } lcdContent: {
            VStack(spacing: 0) {
                lcdBayHeaderBanner(
                    title: playlist.name,
                    subtitle: "\(playlist.tracks.count) track\(playlist.tracks.count == 1 ? "" : "s") · \(durationLabel)"
                ) {
                    playlistMosaicArtwork(tracks: playlist.tracks, tileSize: 56)
                }

                Rectangle()
                    .fill(HiFiColors.lcdText.opacity(0.16))
                    .frame(height: 1)

                if playlist.tracks.isEmpty {
                    lcdEmptyState(
                        icon: "music.note.list",
                        title: "This Playlist Is Empty",
                        subtitle: "Right-click any album or click + on any track in All Music to add songs here."
                    ) {
                        Button("Browse All Music") {
                            sidebarDestination = .library
                        }
                        .buttonStyle(LCDPillButtonStyle(isSelected: true))
                        .controlSize(.small)
                    }
                } else {
                    playlistLCDColumnHeader
                    Rectangle()
                        .fill(HiFiColors.lcdText.opacity(0.16))
                        .frame(height: 1)

                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(playlist.tracks.enumerated()), id: \.element.id) { index, track in
                                playlistTrackRow(
                                    playlistID: playlist.id,
                                    track: track,
                                    index: index,
                                    totalCount: playlist.tracks.count,
                                    allTracks: playlist.tracks
                                )
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                        .padding(.bottom, 24)
                    }
                }
            }
        }
    }

    private var playlistLCDColumnHeader: some View {
        HStack(spacing: 6) {
            Text("#")
                .frame(width: 30, alignment: .trailing)
            Color.clear
                .frame(width: 46, height: 1)
            Text("TRACK / ARTIST · ALBUM")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("PLAYS")
                .frame(width: 54, alignment: .trailing)
            Text("SRC")
                .frame(width: 56, alignment: .center)
            Text("RATE")
                .frame(width: 70, alignment: .center)
            Text("DL")
                .frame(width: 24, alignment: .center)
            Text("TIME")
                .frame(width: 48, alignment: .trailing)
            Text("ORDER")
                .frame(width: 74, alignment: .trailing)
        }
        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
        .tracking(0.7)
        .foregroundStyle(HiFiColors.lcdTextDim)
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .background(HiFiColors.lcdText.opacity(0.05))
    }

    @ViewBuilder
    private func playlistMosaicArtwork(
        tracks: [DigitalTrack],
        tileSize: CGFloat = 88,
        emptyIcon: String = "music.note.list"
    ) -> some View {
        let slots: [DigitalTrack] = {
            var seenAlbumIDs = Set<String>()
            var result: [DigitalTrack] = []
            for track in tracks {
                if seenAlbumIDs.insert(track.albumID).inserted {
                    result.append(track)
                    if result.count == 4 { break }
                }
            }
            return result
        }()
        let halfTile = max(12, (tileSize - 1) / 2.0)

        Group {
            if slots.isEmpty {
                RoundedRectangle(cornerRadius: 4)
                    .fill(HiFiColors.lcdText.opacity(0.08))
                    .overlay {
                        Image(systemName: emptyIcon)
                            .font(.system(size: tileSize * 0.36))
                            .foregroundStyle(HiFiColors.lcdTextDim)
                    }
            } else if slots.count < 4, let first = slots.first {
                playlistTrackArtworkTile(track: first, size: tileSize)
            } else {
                VStack(spacing: 1) {
                    HStack(spacing: 1) {
                        playlistTrackArtworkTile(track: slots[0], size: halfTile)
                        playlistTrackArtworkTile(track: slots[1], size: halfTile)
                    }
                    HStack(spacing: 1) {
                        playlistTrackArtworkTile(track: slots[2], size: halfTile)
                        playlistTrackArtworkTile(track: slots[3], size: halfTile)
                    }
                }
            }
        }
        .frame(width: tileSize, height: tileSize)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(HiFiColors.lcdText.opacity(0.24), lineWidth: 0.75)
        )
    }

    @ViewBuilder
    private func albumMosaicArtwork(
        albums: [DigitalAlbum],
        tileSize: CGFloat = 56,
        emptyIcon: String = "square.grid.2x2"
    ) -> some View {
        let slots = Array(albums.prefix(4))
        let halfTile = max(12, (tileSize - 1) / 2.0)

        Group {
            if slots.isEmpty {
                RoundedRectangle(cornerRadius: 4)
                    .fill(HiFiColors.lcdText.opacity(0.08))
                    .overlay {
                        Image(systemName: emptyIcon)
                            .font(.system(size: tileSize * 0.36))
                            .foregroundStyle(HiFiColors.lcdTextDim)
                    }
            } else if slots.count < 4, let first = slots.first {
                albumArtwork(for: first, size: tileSize)
            } else {
                VStack(spacing: 1) {
                    HStack(spacing: 1) {
                        albumArtwork(for: slots[0], size: halfTile)
                        albumArtwork(for: slots[1], size: halfTile)
                    }
                    HStack(spacing: 1) {
                        albumArtwork(for: slots[2], size: halfTile)
                        albumArtwork(for: slots[3], size: halfTile)
                    }
                }
            }
        }
        .frame(width: tileSize, height: tileSize)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(HiFiColors.lcdText.opacity(0.24), lineWidth: 0.75)
        )
    }

    @ViewBuilder
    private func playlistTrackArtworkTile(track: DigitalTrack, size: CGFloat) -> some View {
        switch track.source {
        case .local:
            LocalArtworkThumbnail(
                url: track.localArtworkURL,
                size: size,
                customImage: localLibrary.customFrontCovers[track.albumID],
                album: localLibrary.album(withID: track.albumID)
            )
            .frame(width: size, height: size)
        case .navidrome:
            NavidromeArtworkThumbnail(
                albumID: track.albumID,
                coverArtID: track.coverArtID,
                customImage: navidrome.albumFrontCovers[track.albumID],
                isEnriched: navidrome.enrichedAlbumIDs.contains(track.albumID),
                coverRevision: navidrome.coverRevisionByAlbumID[track.albumID, default: 0],
                isConnected: navidrome.isConnected,
                navidrome: navidrome,
                size: size
            )
            .frame(width: size, height: size)
        }
    }

    private func playlistTrackRow(
        playlistID: UUID,
        track: DigitalTrack,
        index: Int,
        totalCount: Int,
        allTracks: [DigitalTrack]
    ) -> some View {
        let displayTrack = liveStatsTrack(track)
        let isActive = (activePlayingTrackID == track.id)
        let isNavidromeTrack: Bool = {
            if case .navidrome = displayTrack.source { return true }
            return false
        }()
        let downloadState: TrackDownloadState = isNavidromeTrack
            ? offlineDownloads.state(forTrackID: displayTrack.id)
            : .notDownloaded
        let sourceLabel: String = {
            if displayTrack.source == .local { return "LOCAL" }
            return offlineDownloads.isTrackDownloaded(displayTrack.id) ? "OFFLINE" : "SERVER"
        }()

        return HStack(spacing: 6) {
            Button {
                digitalEngine.loadQueue(allTracks, startAt: index, autoPlay: true)
            } label: {
                HStack(spacing: 10) {
                    Text("\(index + 1)")
                        .font(.system(size: 12, weight: isActive ? .bold : .regular, design: .monospaced))
                        .foregroundStyle(isActive ? HiFiColors.lcdText : HiFiColors.lcdTextDim)
                        .frame(width: 30, alignment: .trailing)

                    playlistTrackArtworkTile(track: displayTrack, size: 38)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(HiFiColors.lcdText.opacity(0.22), lineWidth: 0.75)
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayTrack.title)
                            .font(.system(size: 13, weight: isActive ? .bold : .medium))
                            .foregroundStyle(isActive ? HiFiColors.lcdText : HiFiColors.lcdText.opacity(0.88))
                            .lineLimit(1)
                        Text(displayTrack.album.isEmpty ? displayTrack.artist : "\(displayTrack.artist) · \(displayTrack.album)")
                            .font(.system(size: 11))
                            .foregroundStyle(isActive ? HiFiColors.lcdText.opacity(0.78) : HiFiColors.lcdTextDim)
                            .lineLimit(1)
                    }

                    Spacer()

                    Group {
                        if displayTrack.playCount > 0 {
                            Text("▶ \(displayTrack.playCount)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(isActive ? HiFiColors.lcdText : HiFiColors.lcdTextDim)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(HiFiColors.lcdText.opacity(isActive ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: 3))
                                .monospacedDigit()
                        }
                    }
                    .frame(width: 54, alignment: .trailing)

                    Text(sourceLabel)
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HiFiColors.lcdTextDim)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(HiFiColors.lcdText.opacity(0.08), in: RoundedRectangle(cornerRadius: 3))
                        .frame(width: 56, alignment: .center)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Group {
                if isNavidromeTrack {
                    StarRatingView(rating: displayTrack.userRating, compact: true, onLCD: true) { newRating in
                        navidrome.setRating(newRating, forTrack: displayTrack)
                    }
                }
            }
            .frame(width: 70, alignment: .center)

            Group {
                if isNavidromeTrack {
                    TrackDownloadControl(
                        state: downloadState,
                        isConnected: navidrome.isConnected,
                        useLCDStyle: true,
                        onDownload: { navidrome.downloadTrack(displayTrack) },
                        onCancel: { navidrome.cancelTrackDownload(displayTrack.id) },
                        onRemove: { navidrome.removeTrackDownload(displayTrack.id) }
                    )
                }
            }
            .frame(width: 24, alignment: .center)

            Text(displayTrack.formattedDuration)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(isActive ? HiFiColors.lcdText : HiFiColors.lcdTextDim)
                .frame(width: 48, alignment: .trailing)
                .monospacedDigit()

            HStack(spacing: 4) {
                Button {
                    playlistManager.moveTracks(from: IndexSet(integer: index), to: index - 1, inPlaylistID: playlistID)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(index > 0 ? HiFiColors.lcdText : HiFiColors.lcdTextDim.opacity(0.35))
                        .frame(width: 22, height: 24)
                }
                .buttonStyle(.plain)
                .disabled(index == 0)
                .help("Move up")

                Button {
                    playlistManager.moveTracks(from: IndexSet(integer: index), to: index + 2, inPlaylistID: playlistID)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(index + 1 < totalCount ? HiFiColors.lcdText : HiFiColors.lcdTextDim.opacity(0.35))
                        .frame(width: 22, height: 24)
                }
                .buttonStyle(.plain)
                .disabled(index + 1 >= totalCount)
                .help("Move down")

                Button {
                    playlistManager.removeTrack(at: index, fromPlaylistID: playlistID)
                } label: {
                    Image(systemName: "minus.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(HiFiColors.lcdTextDim)
                        .frame(width: 22, height: 24)
                }
                .buttonStyle(.plain)
                .help("Remove from playlist")
            }
            .frame(width: 74, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .frame(height: 54)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(HiFiColors.lcdText.opacity(isActive ? 0.17 : 0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(HiFiColors.lcdText.opacity(isActive ? 0.38 : 0.09), lineWidth: isActive ? 0.9 : 0.5)
        )
        .contextMenu {
            Button {
                digitalEngine.loadQueue(allTracks, startAt: index, autoPlay: true)
            } label: {
                Label("Play Track", systemImage: "play.fill")
            }
            if isNavidromeTrack {
                Menu("Rate Song") {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            navidrome.setRating(displayTrack.userRating == star ? 0 : star, forTrack: displayTrack)
                        } label: {
                            Label("\(star) Star\(star == 1 ? "" : "s")", systemImage: star <= displayTrack.userRating ? "star.fill" : "star")
                        }
                    }
                    if displayTrack.userRating > 0 {
                        Divider()
                        Button("Clear Rating") {
                            navidrome.setRating(0, forTrack: displayTrack)
                        }
                    }
                }
                switch downloadState {
                case .notDownloaded, .failed:
                    Button {
                        navidrome.downloadTrack(displayTrack)
                    } label: {
                        Label("Download for Offline", systemImage: "arrow.down.circle")
                    }
                    .disabled(!navidrome.isConnected)
                case .queued, .downloading:
                    Button {
                        navidrome.cancelTrackDownload(displayTrack.id)
                    } label: {
                        Label("Cancel Download", systemImage: "xmark.circle")
                    }
                case .downloaded:
                    Button(role: .destructive) {
                        navidrome.removeTrackDownload(displayTrack.id)
                    } label: {
                        Label("Remove Download", systemImage: "trash")
                    }
                }
            }
            Menu("Add to Playlist") {
                addToPlaylistMenuItems(tracks: [displayTrack])
            }
            Divider()
            Button(role: .destructive) {
                playlistManager.removeTrack(at: index, fromPlaylistID: playlistID)
            } label: {
                Label("Remove from Playlist", systemImage: "minus.circle")
            }
        }
    }

    private func formatPlaylistDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return "\(hours)h \(mins)m"
        } else if mins > 0 {
            return "\(mins)m \(secs)s"
        } else {
            return "\(secs)s"
        }
    }

    @ViewBuilder
    private func addToPlaylistMenuItems(tracks: [DigitalTrack]) -> some View {
        Button {
            pendingPlaylistTracks = tracks
            alertNewPlaylistName = ""
            showNewPlaylistAlert = true
        } label: {
            Label("New Playlist…", systemImage: "plus")
        }

        if !playlistManager.playlists.isEmpty {
            Divider()
            ForEach(playlistManager.playlists) { playlist in
                Button {
                    playlistManager.addTracks(tracks, toPlaylistID: playlist.id)
                } label: {
                    Label(playlist.name, systemImage: "music.note.list")
                }
            }
        }
    }

    @ViewBuilder
    private func addAlbumToPlaylistMenuItems(_ album: DigitalAlbum) -> some View {
        Button {
            if !album.tracks.isEmpty {
                pendingPlaylistTracks = album.tracks
                alertNewPlaylistName = album.title
                showNewPlaylistAlert = true
            } else {
                Task {
                    let resolved = await resolveTracksForAlbum(album)
                    pendingPlaylistTracks = resolved
                    alertNewPlaylistName = album.title
                    showNewPlaylistAlert = true
                }
            }
        } label: {
            Label("New Playlist…", systemImage: "plus")
        }

        if !playlistManager.playlists.isEmpty {
            Divider()
            ForEach(playlistManager.playlists) { playlist in
                Button {
                    Task {
                        let resolved = await resolveTracksForAlbum(album)
                        guard !resolved.isEmpty else { return }
                        playlistManager.addTracks(resolved, toPlaylistID: playlist.id)
                    }
                } label: {
                    Label(playlist.name, systemImage: "music.note.list")
                }
            }
        }
    }

    private func resolveTracksForAlbum(_ album: DigitalAlbum) async -> [DigitalTrack] {
        if !album.tracks.isEmpty {
            return album.tracks
        }
        switch album.source {
        case .local:
            return localLibrary.album(withID: album.id)?.tracks ?? []
        case .navidrome:
            return await navidrome.resolveTracks(for: album)
        }
    }

    private func openAlbumFromSearch(_ album: DigitalAlbum) {
        dismissSearchDropdown()
        let targetAlbum = combinedAlbums.first(where: { $0.id == album.id }) ?? album
        sidebarDestination = .library
        browseLayout = .albums
        if activeSelectedAlbum?.id != targetAlbum.id {
            openAlbum(targetAlbum)
        }
        pendingAlbumScroll = PendingAlbumScroll(albumID: targetAlbum.id, nonce: UUID())
    }

    private func openAlbum(_ album: DigitalAlbum) {
        if activeSelectedAlbum?.id == album.id {
            closeAlbum()
            return
        }
        let prepared = album.source == .local ? album : navidrome.cachedOrSummaryAlbum(for: album)
        switch album.source {
        case .local:
            navidrome.selectedAlbum = nil
            selectedLocalAlbum = album
        case .navidrome:
            selectedLocalAlbum = nil
            navidrome.selectedAlbum = prepared
        }
        switch album.source {
        case .local:
            Task(priority: .userInitiated) {
                await localLibrary.loadAlbumArtwork(album)
                if selectedLocalAlbum?.id == album.id,
                   let enriched = localLibrary.album(withID: album.id) {
                    selectedLocalAlbum = enriched
                }
            }
        case .navidrome:
            Task { await navidrome.loadAlbumDetails(album) }
        }
    }

    private func closeAlbum() {
        navidrome.selectedAlbum = nil
        selectedLocalAlbum = nil
    }

    private var emptyLibraryView: some View {
        lcdBayContainer(
            bayStatus: "NO SOURCES CONFIGURED"
        ) {
            HStack {
                aluminumEtchedLabel("LIBRARY")
                Spacer()
                aluminumRecessedBadge("0 ALBUMS")
            }
        } lcdContent: {
            lcdEmptyState(
                icon: "music.note.house",
                title: "No Digital Music Sources Configured",
                subtitle: "Add folders on your Mac, mount an SMB network share, or connect your Navidrome server in Settings (⌘,)."
            ) {
                SettingsLink {
                    Label("Open Settings…", systemImage: "gearshape")
                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                }
                .buttonStyle(LCDPillButtonStyle(isSelected: true))
            }
        }
    }

    // MARK: - Shared Catalog Browsing Views

    private func albumGridView(albums: [DigitalAlbum]) -> some View {
        let playlistTargets = playlistManager.playlists.map { DigitalPlaylistMenuTarget(id: $0.id, name: $0.name) }
        return VirtualAlbumGridView(
            albums: albums,
            selectedAlbum: activeSelectedAlbum,
            isDrawerLoading: navidrome.isLoadingAlbum && (activeSelectedAlbum?.tracks.isEmpty ?? false),
            activePlayingTrackID: activePlayingTrackID,
            isConnected: navidrome.isConnected,
            playlistTargets: playlistTargets,
            offlineDownloads: offlineDownloads,
            navidrome: navidrome,
            localLibrary: localLibrary,
            localCustomCovers: localLibrary.customFrontCovers,
            navidromeFrontCovers: navidrome.albumFrontCovers,
            enrichedAlbumIDs: navidrome.enrichedAlbumIDs,
            coverRevisionByAlbumID: navidrome.coverRevisionByAlbumID,
            albumStatsCount: navidrome.albumStatsByID.count,
            isChristmasTheme: christmasThemeEnabled,
            pendingScrollAlbumID: pendingAlbumScroll?.albumID,
            pendingScrollNonce: pendingAlbumScroll?.nonce,
            onClearPendingScroll: {
                pendingAlbumScroll = nil
            },
            onSelectAlbum: { album in
                openAlbum(album)
            },
            onPlayAlbum: { album in
                if !album.tracks.isEmpty {
                    digitalEngine.loadQueue(album.tracks, startAt: 0, autoPlay: true)
                } else {
                    Task {
                        let resolved = await resolveTracksForAlbum(album)
                        if !resolved.isEmpty {
                            digitalEngine.loadQueue(resolved, startAt: 0, autoPlay: true)
                        }
                    }
                }
            },
            onNewPlaylistForAlbum: { album in
                Task {
                    let tracks = await resolveTracksForAlbum(album)
                    guard !tracks.isEmpty else { return }
                    pendingPlaylistTracks = tracks
                    alertNewPlaylistName = ""
                    showNewPlaylistAlert = true
                }
            },
            onAddAlbumToPlaylist: { album, playlistID in
                Task {
                    let tracks = await resolveTracksForAlbum(album)
                    guard !tracks.isEmpty else { return }
                    playlistManager.addTracks(tracks, toPlaylistID: playlistID)
                }
            },
            onDownloadAlbum: { album in
                navidrome.downloadAlbum(album)
            },
            onCancelDownloadAlbum: { album in
                navidrome.cancelAlbumDownload(album)
            },
            onRemoveDownloadAlbum: { album in
                navidrome.removeAlbumDownload(album.id)
            },
            onRateAlbum: { album, star in
                navidrome.setRating(album.userRating == star ? 0 : star, forAlbum: album)
            },
            drawerContent: { album in
                AnyView(focusedAlbumDrawer(album: album))
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func focusedAlbumDrawer(album: DigitalAlbum) -> some View {
        inlineAlbumDetailView(album: album, isLoading: navidrome.isLoadingAlbum && album.tracks.isEmpty)
            .id("album-drawer-\(album.id)")
    }

    private func inlineAlbumDetailView(
        album: DigitalAlbum,
        isLoading: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    closeAlbum()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                }
                .buttonStyle(LCDPillButtonStyle())
                .controlSize(.small)

                Spacer()

                if case .navidrome = album.source {
                    AlbumDownloadControl(
                        state: offlineDownloads.state(forAlbumID: album.id, tracks: album.tracks),
                        isConnected: navidrome.isConnected,
                        useLCDStyle: true,
                        onDownload: { navidrome.downloadAlbum(album) },
                        onCancel: { navidrome.cancelAlbumDownload(album) },
                        onRemove: { navidrome.removeAlbumDownload(album.id) }
                    )
                } else if localLibrary.isAlbumStoredOnComputer(title: album.title, artist: album.artist) {
                    Label("Stored on Mac", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HiFiColors.lcdText)
                } else if let firstURL = album.tracks.first?.localFileURL,
                          localLibrary.isURLOnNetworkMount(firstURL) {
                    Button {
                        Task { await localLibrary.storeLocalOrSMBAlbumOnComputer(album) }
                    } label: {
                        Label("Copy to Mac", systemImage: "arrow.down.circle")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                    .buttonStyle(LCDPillButtonStyle())
                    .controlSize(.small)
                    .disabled(localLibrary.isImportingFiles)
                }

                if !album.tracks.isEmpty {
                    Button {
                        digitalEngine.loadQueue(album.tracks, startAt: 0, autoPlay: true)
                    } label: {
                        Label("Play Album", systemImage: "play.fill")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                    }
                    .buttonStyle(LCDPillButtonStyle(isSelected: true))
                    .controlSize(.small)

                    Menu {
                        addToPlaylistMenuItems(tracks: album.tracks)
                    } label: {
                        Label("Add to Playlist", systemImage: "text.badge.plus")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                    .buttonStyle(LCDPillButtonStyle())
                    .controlSize(.small)
                }
                Spacer()
                Color.clear.frame(width: 36)
            }

            HStack(alignment: .top, spacing: 14) {
                HStack(spacing: -28) {
                    albumArtwork(for: album, size: 86)
                        .frame(width: 86, height: 86)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(HiFiColors.lcdText.opacity(0.24), lineWidth: 0.75)
                        )
                        .christmasSnowCap(christmasThemeEnabled, height: 7, cornerRadius: 6, seed: album.title.hashValue, horizontalInset: 1, topOffset: -2)
                        .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                        .zIndex(2)

                    let detailDiscImg: NSImage? = {
                        switch album.source {
                        case .navidrome: return navidrome.albumDiscImages[album.id]
                        case .local: return localLibrary.customDiscImages[album.id]
                        }
                    }()
                    if let discImg = detailDiscImg {
                        Image(nsImage: discImg)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 78, height: 78)
                            .clipShape(Circle())
                            .shadow(color: .black.opacity(0.28), radius: 4, x: 2, y: 1)
                            .zIndex(1)
                    }
                }
                .compositingGroup()

                VStack(alignment: .leading, spacing: 3.5) {
                    Text(album.title)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(HiFiColors.lcdText)
                        .lineLimit(2)
                    Text(album.artist)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(HiFiColors.lcdText.opacity(0.82))
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        if let year = album.year {
                            Text(String(year))
                        }
                        if let genre = album.genre, !genre.isEmpty {
                            Text(genre)
                        }
                        Text("\(album.tracks.isEmpty ? album.trackCount : album.tracks.count) tracks")
                    }
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(HiFiColors.lcdTextDim)

                    if case .navidrome = album.source {
                        let liveStats = navidrome.albumStatsByID[album.id]
                        let effectiveRating = liveStats?.userRating ?? album.userRating
                        let effectivePlays = max(liveStats?.playCount ?? 0, album.effectivePlayCount)
                        let effectiveLastPlayed = liveStats?.lastPlayed ?? album.effectiveLastPlayed
                        HStack(spacing: 10) {
                            StarRatingView(rating: effectiveRating, onLCD: true) { newRating in
                                navidrome.setRating(newRating, forAlbum: album)
                            }
                            Text("▶ \(effectivePlays) play\(effectivePlays == 1 ? "" : "s")")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdTextDim)
                                .monospacedDigit()
                            if let effectiveLastPlayed {
                                Text("· Last played \(RelativeDateTimeFormatter().localizedString(for: effectiveLastPlayed, relativeTo: Date()))")
                                    .font(.system(size: 11))
                                    .foregroundStyle(HiFiColors.lcdTextDim)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.top, 2)
                    }
                }

                Spacer()

                Button {
                    coverPickerAlbum = album
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 11))
                        Text("Fetch Other Album Covers")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    }
                    .foregroundStyle(HiFiColors.lcdText)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(HiFiColors.lcdText.opacity(0.09))
                    .overlay(
                        Capsule()
                            .strokeBorder(HiFiColors.lcdText.opacity(0.22), lineWidth: 0.75)
                    )
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Fetch other album covers from MusicBrainz")
            }
            .padding(12)
            .background(HiFiColors.lcdText.opacity(0.055))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(HiFiColors.lcdText.opacity(0.16), lineWidth: 0.75))

            if isLoading && album.tracks.isEmpty {
                ProgressView("Loading tracks…")
                    .frame(maxWidth: .infinity).padding(.vertical, 16)
            } else {
                let currentPlaylistSignature = playlistManager.playlists.map { "\($0.id)|\($0.name)" }
                let currentPlaylistTargets = playlistManager.playlists.map { DigitalPlaylistMenuTarget(id: $0.id, name: $0.name) }
                let isServerConnected = navidrome.isConnected
                VStack(spacing: 4) {
                    ForEach(Array(album.tracks.enumerated()), id: \.element.id) { index, track in
                        trackRowView(
                            track: track,
                            index: index,
                            allTracks: album.tracks,
                            playlistSignature: currentPlaylistSignature,
                            playlistTargets: currentPlaylistTargets,
                            isConnected: isServerConnected,
                            applyLiveStats: true,
                            useLCDStyle: true,
                            showSourceBadge: true,
                            useAlbumSubtitle: false
                        )
                    }
                }
            }
        }
        .padding(12)
        .background(HiFiColors.lcdText.opacity(0.075))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(HiFiColors.lcdText.opacity(0.26), lineWidth: 1))
    }

    private func trackRowView(
        track: DigitalTrack,
        index: Int,
        allTracks: [DigitalTrack],
        rankNumber: Int? = nil,
        playlistSignature: [String],
        playlistTargets: [DigitalPlaylistMenuTarget],
        isConnected: Bool,
        applyLiveStats: Bool = true,
        useLCDStyle: Bool = false,
        showSourceBadge: Bool = false,
        useAlbumSubtitle: Bool = false
    ) -> some View {
        let displayTrack = applyLiveStats ? liveStatsTrack(track) : track
        let isNavidrome: Bool = {
            if case .navidrome = displayTrack.source { return true }
            return false
        }()
        let downloadState: TrackDownloadState = isNavidrome
            ? offlineDownloads.state(forTrackID: displayTrack.id)
            : .notDownloaded
        let sourceBadgeText: String? = showSourceBadge
            ? (displayTrack.source == .local ? "LOCAL" : (offlineDownloads.isTrackDownloaded(displayTrack.id) ? "OFFLINE" : "SERVER"))
            : nil
        return DigitalTrackRowView(
            track: displayTrack,
            index: index,
            rankNumber: rankNumber,
            isActive: activePlayingTrackID == displayTrack.id,
            playlistSignature: playlistSignature,
            playlistTargets: playlistTargets,
            downloadState: downloadState,
            isConnected: isConnected,
            useLCDStyle: useLCDStyle,
            sourceBadgeLabel: sourceBadgeText,
            useAlbumSubtitle: useAlbumSubtitle,
            onPlay: { digitalEngine.loadQueue(allTracks, startAt: index, autoPlay: true) },
            onRate: isNavidrome ? { newRating in
                navidrome.setRating(newRating, forTrack: displayTrack)
            } : nil,
            onDownload: isNavidrome ? { navidrome.downloadTrack(displayTrack) } : nil,
            onCancelDownload: isNavidrome ? { navidrome.cancelTrackDownload(displayTrack.id) } : nil,
            onRemoveDownload: isNavidrome ? { navidrome.removeTrackDownload(displayTrack.id) } : nil,
            onNewPlaylist: {
                pendingPlaylistTracks = [displayTrack]
                alertNewPlaylistName = ""
                showNewPlaylistAlert = true
            },
            onAddToPlaylist: { playlistID in
                playlistManager.addTracks([displayTrack], toPlaylistID: playlistID)
            },
            playlistMenu: { addToPlaylistMenuItems(tracks: [displayTrack]) }
        ).equatable()
    }

    private func trackListView(tracks: [DigitalTrack]) -> some View {
        virtualTrackTableView(tracks: tracks, useLCDStyle: true)
    }

    private func virtualTrackTableView(
        tracks: [DigitalTrack],
        showRankNumbers: Bool = false,
        bottomInset: CGFloat = 0,
        useLCDStyle: Bool = false
    ) -> some View {
        let currentPlaylistTargets = playlistManager.playlists.map {
            DigitalPlaylistMenuTarget(id: $0.id, name: $0.name)
        }
        let artworkVersion = navidrome.albumFrontCovers.count
            + navidrome.coverRevisionByAlbumID.values.reduce(0, +)
            + localLibrary.customFrontCovers.count
        return VirtualTrackTableView(
            tracks: tracks,
            activeTrackID: activePlayingTrackID,
            isConnected: navidrome.isConnected,
            playlistTargets: currentPlaylistTargets,
            offlineDownloads: offlineDownloads,
            navidrome: navidrome,
            localLibrary: localLibrary,
            artworkVersion: artworkVersion,
            showRankNumbers: showRankNumbers,
            bottomInset: bottomInset,
            useLCDStyle: useLCDStyle,
            onPlay: { queue, index in
                digitalEngine.loadQueue(queue, startAt: index, autoPlay: true)
            },
            onRate: { track, newRating in
                navidrome.setRating(newRating, forTrack: track)
            },
            onDownload: { track in
                navidrome.downloadTrack(track)
            },
            onCancelDownload: { trackID in
                navidrome.cancelTrackDownload(trackID)
            },
            onRemoveDownload: { trackID in
                navidrome.removeTrackDownload(trackID)
            },
            onNewPlaylist: { track in
                pendingPlaylistTracks = [track]
                alertNewPlaylistName = ""
                showNewPlaylistAlert = true
            },
            onAddToPlaylist: { track, playlistID in
                playlistManager.addTracks([track], toPlaylistID: playlistID)
            }
        )
        .environment(\.colorScheme, useLCDStyle ? .light : .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func searchDropdownPopover(scale headerScale: CGFloat) -> some View {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let localMatches = localLibrary.search(query: trimmedQuery)
        let remoteMatches = navidrome.isConnected ? navidrome.searchResults : nil

        let instantRemoteAlbums: [DigitalAlbum] = navidrome.isConnected
            ? navidrome.albums.filter {
                $0.title.localizedCaseInsensitiveContains(trimmedQuery) ||
                $0.artist.localizedCaseInsensitiveContains(trimmedQuery)
            }
            : []
        let remoteAlbums = remoteMatches?.albums ?? []
        var seenAlbumIDs = Set<String>()
        let mergedAlbums = (localMatches.albums + remoteAlbums + instantRemoteAlbums).filter {
            seenAlbumIDs.insert($0.id).inserted
        }

        let instantRemoteTracks: [DigitalTrack] = navidrome.isConnected
            ? navidrome.albums.flatMap(\.tracks).filter {
                $0.title.localizedCaseInsensitiveContains(trimmedQuery) ||
                $0.artist.localizedCaseInsensitiveContains(trimmedQuery) ||
                $0.album.localizedCaseInsensitiveContains(trimmedQuery)
            }
            : []
        var seenTrackIDs = Set<String>()
        let mergedTracks = (localMatches.tracks + (remoteMatches?.tracks ?? []) + instantRemoteTracks).filter {
            seenTrackIDs.insert($0.id).inserted
        }

        return VStack(alignment: .leading, spacing: 0) {
            // Sage-LCD Popover Header
            HStack(spacing: 8) {
                Text(navidrome.isSearching ? "SEARCHING…" : "SEARCH RESULTS")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(HiFiColors.lcdText)

                Spacer()

                Text("\(mergedAlbums.count) ALBUMS · \(mergedTracks.count) TRACKS")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HiFiColors.lcdTextDim)

                Button {
                    dismissSearchDropdown()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(HiFiColors.lcdTextDim)
                        .padding(4)
                        .background(HiFiColors.lcdText.opacity(0.10))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close search results")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Rectangle()
                .fill(HiFiColors.lcdText.opacity(0.16))
                .frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if navidrome.isSearching && mergedAlbums.isEmpty && mergedTracks.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Searching library…")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdTextDim)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                    } else if mergedAlbums.isEmpty && mergedTracks.isEmpty {
                        Text("No albums or tracks matching \"\(trimmedQuery)\"")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(HiFiColors.lcdTextDim)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    } else {
                        if !mergedAlbums.isEmpty {
                            Text("ALBUMS (\(mergedAlbums.count))")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdTextDim)
                                .padding(.horizontal, 4)

                            LazyVStack(spacing: 3) {
                                ForEach(mergedAlbums) { album in
                                    Button {
                                        openAlbumFromSearch(album)
                                    } label: {
                                        HStack(spacing: 9) {
                                            albumArtwork(for: album, size: 38)
                                                .frame(width: 38, height: 38)
                                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 4)
                                                        .strokeBorder(HiFiColors.lcdText.opacity(0.28), lineWidth: 0.75)
                                                )

                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(album.title)
                                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                                    .foregroundStyle(HiFiColors.lcdText)
                                                    .lineLimit(1)

                                                Text(album.artist + (album.year.map { " · \($0)" } ?? ""))
                                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                                    .foregroundStyle(HiFiColors.lcdTextDim)
                                                    .lineLimit(1)
                                            }

                                            Spacer(minLength: 6)

                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(HiFiColors.lcdTextDim)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .background(HiFiColors.lcdText.opacity(0.07))
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        if !mergedTracks.isEmpty {
                            Text("TRACKS (\(mergedTracks.count))")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdTextDim)
                                .padding(.horizontal, 4)
                                .padding(.top, mergedAlbums.isEmpty ? 0 : 4)

                            LazyVStack(spacing: 3) {
                                ForEach(Array(mergedTracks.enumerated()), id: \.element.id) { idx, track in
                                    let isActive = (activePlayingTrackID == track.id)
                                    Button {
                                        digitalEngine.loadQueue(mergedTracks, startAt: idx, autoPlay: true)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: isActive ? "speaker.wave.2.fill" : "music.note")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(isActive ? HiFiColors.lcdText : HiFiColors.lcdTextDim)
                                                .frame(width: 14)

                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(track.title)
                                                    .font(.system(size: 11.5, weight: isActive ? .bold : .semibold, design: .monospaced))
                                                    .foregroundStyle(HiFiColors.lcdText)
                                                    .lineLimit(1)

                                                Text("\(track.artist) — \(track.album)")
                                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                                    .foregroundStyle(HiFiColors.lcdTextDim)
                                                    .lineLimit(1)
                                            }

                                            Spacer(minLength: 6)

                                            Text(track.formattedDuration)
                                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(HiFiColors.lcdTextDim)
                                                .monospacedDigit()
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .background(isActive ? HiFiColors.lcdText.opacity(0.16) : HiFiColors.lcdText.opacity(0.06))
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding(10)
            }
            .frame(maxHeight: 400)
        }
        .frame(width: 360 * min(1.35, headerScale))
        .background(
            SurfaceGradientView(
                image: christmasThemeEnabled ? SurfaceGradientTexture.christmasLcd : SurfaceGradientTexture.lcd
            )
        )
        .iTunesRecessedBevel(RoundedRectangle(cornerRadius: 4))
        .padding(8 * min(1.25, headerScale))
        .background {
            BrushedAluminumSurface(
                cornerRadius: 7,
                isDarkAnodized: false,
                shadowColor: .black.opacity(0.50),
                shadowRadius: 14,
                shadowY: 8,
                isChristmasTheme: christmasThemeEnabled
            )
        }
        .christmasSnowCap(christmasThemeEnabled, height: 9, cornerRadius: 7, seed: 56, horizontalInset: 2, topOffset: -2.5)
    }

    @ViewBuilder
    private func albumArtwork(for album: DigitalAlbum, size: CGFloat) -> some View {
        switch album.source {
        case .local:
            LocalArtworkThumbnail(url: album.localArtworkURL, size: size,
                customImage: localLibrary.customFrontCovers[album.id], album: album)
        case .navidrome:
            NavidromeArtworkThumbnail(
                albumID: album.id,
                coverArtID: album.coverArtID,
                customImage: navidrome.albumFrontCovers[album.id],
                isEnriched: navidrome.enrichedAlbumIDs.contains(album.id),
                coverRevision: navidrome.coverRevisionByAlbumID[album.id, default: 0],
                isConnected: navidrome.isConnected,
                navidrome: navidrome,
                size: size
            )
        }
    }
}

private struct DigitalNowPlayingDeckContainer: View {
    let localLibrary: LocalMusicLibraryManager
    let digitalEngine: DigitalAudioPlayerEngine
    let navidrome: NavidromeServerManager
    let offlineDownloads: OfflineDownloadManager

    @Binding var playerMode: AppPlayerMode
    @Binding var browseLayout: BrowseLayout
    @Binding var searchQuery: String
    @Binding var isSearchDropdownOpen: Bool
    var isSearchFieldFocused: FocusState<Bool>.Binding
    let onReopenSearchDropdown: () -> Void
    let onBrowseLayoutSelected: () -> Void

    @State private var deckContainerWidth: CGFloat = 1200

    private var headerScale: CGFloat {
        min(1.85, max(1.0, deckContainerWidth / 1180.0))
    }

    var body: some View {
        DigitalNowPlayingDeckView(
            localLibrary: localLibrary,
            digitalEngine: digitalEngine,
            navidrome: navidrome,
            offlineDownloads: offlineDownloads,
            deckContainerWidth: deckContainerWidth,
            headerScale: headerScale,
            playerMode: $playerMode,
            browseLayout: $browseLayout,
            searchQuery: $searchQuery,
            isSearchDropdownOpen: $isSearchDropdownOpen,
            isSearchFieldFocused: isSearchFieldFocused,
            onReopenSearchDropdown: onReopenSearchDropdown,
            onBrowseLayoutSelected: onBrowseLayoutSelected
        )
        .background {
            GeometryReader { geo in
                Color.clear
                    .preference(key: DeckWidthPreferenceKey.self, value: geo.size.width)
            }
        }
        .onPreferenceChange(DeckWidthPreferenceKey.self) { width in
            if abs(width - deckContainerWidth) > 1 {
                deckContainerWidth = width
            }
        }
    }
}

private struct DigitalNowPlayingDeckView: View {
    @ObservedObject var localLibrary: LocalMusicLibraryManager
    @ObservedObject var digitalEngine: DigitalAudioPlayerEngine
    @ObservedObject var navidrome: NavidromeServerManager
    @ObservedObject var offlineDownloads: OfflineDownloadManager

    let deckContainerWidth: CGFloat
    let headerScale: CGFloat
    @Binding var playerMode: AppPlayerMode
    @Binding var browseLayout: BrowseLayout
    @Binding var searchQuery: String
    @Binding var isSearchDropdownOpen: Bool
    var isSearchFieldFocused: FocusState<Bool>.Binding
    let onReopenSearchDropdown: () -> Void
    let onBrowseLayoutSelected: () -> Void

    @AppStorage("com.iDigiPlayer.spinDiscInDigitalMode") private var spinDiscInDigitalMode: Bool = true
    @AppStorage(AppThemeDefaults.christmasThemeKey) private var christmasThemeEnabled: Bool = false

    @State private var prevGlowPulse: Bool = false
    @State private var playGlowPulse: Bool = false
    @State private var nextGlowPulse: Bool = false

    var body: some View {
        let s = headerScale

        VStack(spacing: 8 * s) {
            if deckContainerWidth >= 980 {
                // Single-row console: Transport + Art left, full-bleed LCD center, Volume | Browser controls right.
                HStack(alignment: .center, spacing: 14 * s) {
                    digitalTransportButtons
                        .fixedSize()

                    nowPlayingArtworkView
                        .fixedSize()

                    nowPlayingLCD
                        .frame(minWidth: 240 * s, idealWidth: 420 * s, maxWidth: .infinity)

                    DigitalVolumeControlStrip(digitalEngine: digitalEngine, scale: s)
                        .fixedSize()
                        .tutorialTarget(.digitalVolumeStrip)

                    Rectangle()
                        .fill(Color.black.opacity(0.18))
                        .frame(width: 1, height: 68 * s)
                        .overlay(alignment: .trailing) {
                            Color.white.opacity(0.45).frame(width: 0.5)
                        }

                    rightLibraryCluster
                        .fixedSize()
                        .tutorialTarget(.digitalTopRightCluster)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if deckContainerWidth >= 620 {
                // Compact fallback for narrower windows.
                VStack(spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        nowPlayingArtworkView.fixedSize()
                        nowPlayingLCD
                            .frame(minWidth: 240, maxWidth: .infinity)
                        settingsDeckButton
                    }

                    HStack(alignment: .center, spacing: 12) {
                        digitalTransportButtons.fixedSize()
                        DigitalVolumeControlStrip(digitalEngine: digitalEngine, scale: s)
                            .fixedSize()
                            .tutorialTarget(.digitalVolumeStrip)
                        Spacer(minLength: 8)
                        libraryLayoutPicker
                            .tutorialTarget(.digitalTopRightCluster)
                            .foregroundStyle(Color(white: 0.18))
                            .environment(\.colorScheme, .light)
                        librarySearchField
                            .frame(width: 210)
                            .foregroundStyle(Color(white: 0.18))
                            .environment(\.colorScheme, .light)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // Ultra-narrow fallback.
                VStack(spacing: 8) {
                    HStack(alignment: .top, spacing: 10) {
                        nowPlayingArtworkView.fixedSize()
                        nowPlayingLCD
                        settingsDeckButton
                    }
                    HStack(spacing: 12) {
                        digitalTransportButtons.fixedSize()
                        Spacer(minLength: 4)
                        DigitalVolumeControlStrip(digitalEngine: digitalEngine, scale: s)
                            .fixedSize()
                            .tutorialTarget(.digitalVolumeStrip)
                    }
                    HStack(spacing: 8) {
                        libraryLayoutPicker
                            .tutorialTarget(.digitalTopRightCluster)
                        librarySearchField
                    }
                    .foregroundStyle(Color(white: 0.18))
                    .environment(\.colorScheme, .light)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let err = digitalEngine.errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(err)
                        .lineLimit(2)
                    Spacer()
                }
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Color(red: 0.75, green: 0.12, blue: 0.10))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.red.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(.horizontal, 14 * s)
        .padding(.vertical, 10 * s)
        .overlay(alignment: .topTrailing) {
            if deckContainerWidth >= 980 {
                settingsDeckButton
                    .padding(.top, 6 * s)
                    .padding(.trailing, 8 * s)
            }
        }
    }

    private var settingsDeckButton: some View {
        let s = headerScale
        return SettingsLink {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 11 * s, weight: .semibold))
        }
        .buttonStyle(DigitalGlassButtonStyle(diameter: 24 * s))
        .help("Settings…")
        .accessibilityLabel("Settings")
    }

    private var rightLibraryCluster: some View {
        let s = headerScale
        return VStack(alignment: .center, spacing: 10 * s) {
            libraryLayoutPicker

            librarySearchField
                .frame(width: 224 * s)
        }
        .foregroundStyle(Color(white: 0.18))
        .environment(\.colorScheme, .light)
    }

    private var nowPlayingLCD: some View {
        let s = headerScale
        let showQueueColumn = deckContainerWidth >= 1450 && !digitalEngine.queue.isEmpty
        let nextTrackTitle: String? = {
            let nextIdx = digitalEngine.currentQueueIndex + 1
            guard nextIdx >= 0, nextIdx < digitalEngine.queue.count else { return nil }
            return digitalEngine.queue[nextIdx].title
        }()
        let effectiveDuration = digitalEngine.duration > 0
            ? digitalEngine.duration
            : (digitalEngine.currentTrack?.duration ?? 0.0)

        return VStack(alignment: .leading, spacing: 5 * s) {
            HStack(spacing: 6 * s) {
                Text(sourceBadgeLabel)
                    .font(.system(size: 10 * s, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .shadow(color: .white.opacity(0.60), radius: 1.5 * s)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 5 * s)
                    .padding(.vertical, 1.5 * s)
                    .background(HiFiColors.lcdText.opacity(0.20))
                    .clipShape(RoundedRectangle(cornerRadius: 2 * s))

                if let track = digitalEngine.currentTrack {
                    Text(track.audioQualitySummary)
                        .font(.system(size: 10 * s, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HiFiColors.lcdTextDim)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .layoutPriority(-1)

                    if case .navidrome = track.source {
                        let liveStats = navidrome.trackStatsByID[track.id]
                        let liveRating = liveStats?.userRating ?? track.userRating
                        let livePlayCount = max(liveStats?.playCount ?? 0, track.playCount)

                        if offlineDownloads.isTrackDownloaded(track.id) {
                            Text("OFFLINE")
                                .font(.system(size: 9 * s, weight: .bold, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdText)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 4 * s)
                                .padding(.vertical, 1 * s)
                                .background(HiFiColors.lcdText.opacity(0.18), in: RoundedRectangle(cornerRadius: 2 * s))
                        }

                        if livePlayCount > 0 {
                            Text("▶ \(livePlayCount)")
                                .font(.system(size: 9.5 * s, weight: .bold, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdTextDim)
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        StarRatingView(rating: liveRating, compact: true, onLCD: true) { newRating in
                            navidrome.setRating(newRating, forTrack: track)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }

                Spacer(minLength: 4 * s)

                if digitalEngine.isBuffering {
                    Text("BUFFERING")
                        .font(.system(size: 10 * s, weight: .bold, design: .monospaced))
                        .foregroundStyle(HiFiColors.lcdText)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                } else {
                    Text(digitalEngine.playbackState.rawValue.uppercased())
                        .font(.system(size: 10 * s, weight: .bold, design: .monospaced))
                        .foregroundStyle(HiFiColors.lcdTextDim)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            HStack(alignment: .center, spacing: 12 * s) {
                VStack(alignment: .leading, spacing: 3 * s) {
                    Text(digitalEngine.currentTrack?.title ?? "No Track Selected")
                        .font(.system(size: 16 * s, weight: .bold, design: .monospaced))
                        .foregroundStyle(HiFiColors.lcdText)
                        .lineLimit(1)

                    Text(nowPlayingSubtitle)
                        .font(.system(size: 12 * s, weight: .medium, design: .monospaced))
                        .foregroundStyle(HiFiColors.lcdTextDim)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if showQueueColumn {
                    let rightQueueLimit = min(deckContainerWidth * 0.28, 300 * s)
                    VStack(alignment: .trailing, spacing: 3 * s) {
                        Text("TRACK \(digitalEngine.currentQueueIndex + 1) / \(digitalEngine.queue.count)")
                            .font(.system(size: 10.5 * s, weight: .bold, design: .monospaced))
                            .foregroundStyle(HiFiColors.lcdTextDim)

                        if let nextTrackTitle {
                            Text("NEXT: \(nextTrackTitle)")
                                .font(.system(size: 11 * s, weight: .medium, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdTextDim)
                                .lineLimit(1)
                                .frame(maxWidth: rightQueueLimit, alignment: .trailing)
                        }
                    }
                    .frame(maxWidth: rightQueueLimit, alignment: .trailing)
                }
            }
            .frame(height: 38 * s)

            DigitalDeckScrubberRow(
                digitalEngine: digitalEngine,
                effectiveDuration: effectiveDuration,
                headerScale: s
            )
        }
        .padding(.horizontal, 12 * s)
        .padding(.vertical, 9 * s)
        .frame(minHeight: 104 * s)
        .background(
            SurfaceGradientView(
                image: christmasThemeEnabled ? SurfaceGradientTexture.christmasLcd : SurfaceGradientTexture.lcd
            )
        )
        .iTunesRecessedBevel(RoundedRectangle(cornerRadius: 4))
        .lcdBacklightDimmed(digitalEngine.currentTrack == nil, shape: RoundedRectangle(cornerRadius: 4))
        .christmasSnowCap(christmasThemeEnabled, height: 8 * s, cornerRadius: 4, seed: 61, horizontalInset: 2, topOffset: -2)
    }

    private var digitalTransportButtons: some View {
        let s = headerScale
        let isPlaying = digitalEngine.playbackState == .playing
        let transportGlow = Color.white

        return HStack(spacing: 5 * s) {
            Button {
                triggerTransportPulse { prevGlowPulse = $0 }
                digitalEngine.previousTrack()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: 13 * s, weight: .semibold))
            }
            .buttonStyle(DigitalGlassButtonStyle(
                diameter: 34 * s,
                backlightGlow: prevGlowPulse ? transportGlow : nil
            ))
            .accessibilityLabel("Previous track")

            Button {
                triggerTransportPulse { playGlowPulse = $0 }
                digitalEngine.togglePlayPause()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 16 * s, weight: .bold))
            }
            .buttonStyle(DigitalGlassButtonStyle(
                diameter: 44 * s,
                backlightGlow: (isPlaying || playGlowPulse) ? transportGlow : nil
            ))
            .accessibilityLabel(isPlaying ? "Pause" : "Play")

            Button {
                triggerTransportPulse { nextGlowPulse = $0 }
                digitalEngine.nextTrack()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 13 * s, weight: .semibold))
            }
            .buttonStyle(DigitalGlassButtonStyle(
                diameter: 34 * s,
                backlightGlow: nextGlowPulse ? transportGlow : nil
            ))
            .accessibilityLabel("Next track")
        }
        .disabled(digitalEngine.queue.isEmpty)
    }

    private func triggerTransportPulse(_ setPulse: @escaping (Bool) -> Void) {
        setPulse(true)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(260))
            withAnimation(.easeOut(duration: 0.25)) {
                setPulse(false)
            }
        }
    }

    private var sourceBadgeLabel: String {
        guard let track = digitalEngine.currentTrack else { return "DIGITAL" }
        switch track.source {
        case .local: return "LOCAL"
        case .navidrome: return "NAVIDROME"
        }
    }

    private var nowPlayingSubtitle: String {
        guard let track = digitalEngine.currentTrack else {
            return "Select an album or track below"
        }
        return "\(track.artist) — \(track.album)"
    }

    @ViewBuilder
    private var nowPlayingArtworkView: some View {
        let s = headerScale
        let coverSize = 104 * s
        let isSpinning = digitalEngine.playbackState == .playing && spinDiscInDigitalMode
        if let track = digitalEngine.currentTrack {
            switch track.source {
            case .local:
                artworkWithDisc(
                    cover: LocalArtworkThumbnail(
                        url: track.localArtworkURL,
                        size: coverSize,
                        customImage: localLibrary.customFrontCovers[track.albumID],
                        album: localLibrary.album(withID: track.albumID)
                    ),
                    discImage: localLibrary.customDiscImages[track.albumID],
                    isSpinning: isSpinning
                )
            case .navidrome:
                artworkWithDisc(
                    cover: NavidromeArtworkThumbnail(
                        albumID: track.albumID,
                        coverArtID: track.coverArtID,
                        customImage: navidrome.albumFrontCovers[track.albumID],
                        isEnriched: navidrome.enrichedAlbumIDs.contains(track.albumID),
                        coverRevision: navidrome.coverRevisionByAlbumID[track.albumID, default: 0],
                        isConnected: navidrome.isConnected,
                        navidrome: navidrome,
                        size: coverSize
                    ),
                    discImage: navidrome.albumDiscImages[track.albumID],
                    isSpinning: isSpinning
                )
            }
        } else {
            ZStack {
                LinearGradient(
                    colors: [Color.black.opacity(0.42), Color.black.opacity(0.28)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                Image(systemName: "music.note")
                    .font(.system(size: 24 * s))
                    .foregroundStyle(Color.white.opacity(0.38))
            }
            .frame(width: coverSize, height: coverSize)
            .iTunesRecessedBevel(RoundedRectangle(cornerRadius: 5))
        }
    }

    private func artworkWithDisc<Cover: View>(
        cover: Cover,
        discImage: NSImage?,
        isSpinning: Bool
    ) -> some View {
        let s = headerScale
        let coverSize = 104 * s
        let discSize = 96 * s
        return HStack(spacing: -34 * s) {
            cover
                .frame(width: coverSize, height: coverSize)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(Color.black.opacity(0.45), lineWidth: 1)
                )
                .christmasSnowCap(christmasThemeEnabled, height: 8 * s, cornerRadius: 5, seed: 62, horizontalInset: 1, topOffset: -2)
                .shadow(color: .black.opacity(0.4), radius: 4, x: 1, y: 1)
                .zIndex(2)

            if let discImage {
                SpinningDiscView(image: discImage, diameter: discSize, isSpinning: isSpinning)
                    .equatable()
                    .zIndex(1)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
    }

    private var libraryLayoutPicker: some View {
        let s = headerScale
        return HStack(spacing: -1) {
            ForEach(BrowseLayout.allCases) { mode in
                Button(mode.rawValue) {
                    browseLayout = mode
                    onBrowseLayoutSelected()
                }
                    .buttonStyle(DigitalGlassButtonStyle(
                        selected: browseLayout == mode,
                        height: 27 * s,
                        horizontalPadding: 14 * s,
                        fontSize: 12 * s,
                        segment: mode == .albums ? -1 : 1
                    ))
            }
        }
        .fixedSize()
    }

    private var librarySearchField: some View {
        let s = headerScale
        return HStack(spacing: 6 * s) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5 * s, weight: .medium))
                .foregroundStyle(Color(white: 0.42))
                .simultaneousGesture(
                    TapGesture().onEnded {
                        onReopenSearchDropdown()
                    }
                )

            TextField("Search artists, albums, tracks…", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5 * s))
                .focused(isSearchFieldFocused)
                .onSubmit {
                    onReopenSearchDropdown()
                }
                .simultaneousGesture(
                    TapGesture().onEnded {
                        onReopenSearchDropdown()
                    }
                )

            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                    isSearchDropdownOpen = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5 * s))
                        .foregroundStyle(Color(white: 0.45))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10 * s)
        .frame(height: 27 * s)
        .background(
            LinearGradient(
                colors: [Color(white: 0.94), Color.white],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .iTunesRecessedBevel(Capsule())
    }
}

/// Isolated volume strip subscribing to `volumeLevelsPublisher` so dragging volume
/// only redraws the volume bar without invalidating the deck or library browser.
private struct DigitalVolumeControlStrip: View {
    let digitalEngine: DigitalAudioPlayerEngine
    let scale: CGFloat

    @State private var levels: DigitalAudioPlayerEngine.VolumeLevels

    init(digitalEngine: DigitalAudioPlayerEngine, scale: CGFloat) {
        self.digitalEngine = digitalEngine
        self.scale = scale
        self._levels = State(initialValue: digitalEngine.volumeLevelsPublisher.value)
    }

    var body: some View {
        HStack(spacing: 8 * scale) {
            Button {
                digitalEngine.toggleMute()
            } label: {
                Image(systemName: levels.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 12 * scale, weight: .semibold))
            }
            .buttonStyle(DigitalGlassButtonStyle(
                selected: levels.isMuted,
                diameter: 30 * scale,
                tone: .amberOrange
            ))
            .accessibilityLabel(levels.isMuted ? "Unmute" : "Mute")

            DigitalGlassVolume(volume: levels.volume, muted: levels.isMuted, scale: scale) { newVolume in
                if digitalEngine.isMuted && newVolume > 0 {
                    digitalEngine.isMuted = false
                }
                digitalEngine.volume = newVolume
            }
        }
        .onReceive(digitalEngine.volumeLevelsPublisher) { updated in
            levels = updated
        }
    }
}

/// Isolated playhead scrubber row so 10 Hz `currentTimePublisher` ticks only re-evaluate the timeline bar.
private struct DigitalDeckScrubberRow: View {
    let digitalEngine: DigitalAudioPlayerEngine
    let effectiveDuration: TimeInterval
    let headerScale: CGFloat

    @State private var playheadTime: TimeInterval = 0.0
    @State private var isScrubbing: Bool = false
    @State private var scrubPreviewTime: TimeInterval = 0.0

    var body: some View {
        let s = headerScale
        let activeTime = isScrubbing ? scrubPreviewTime : playheadTime
        let progress = effectiveDuration > 0 ? max(0.0, min(1.0, activeTime / effectiveDuration)) : 0.0

        HStack(spacing: 8 * s) {
            Text(formatTime(activeTime))
                .font(.system(size: 12 * s, weight: .semibold, design: .monospaced))
                .foregroundStyle(HiFiColors.lcdText)
                .monospacedDigit()

            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let thumbX = width * progress
                let thumbSize = 12 * s

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2 * s)
                        .fill(HiFiColors.lcdTrackGroove)
                        .frame(height: 4.5 * s)

                    RoundedRectangle(cornerRadius: 2 * s)
                        .fill(HiFiColors.lcdTrackFill)
                        .frame(width: max(0, thumbX), height: 4.5 * s)

                    DiamondShape()
                        .fill(HiFiColors.lcdText)
                        .frame(width: thumbSize, height: thumbSize)
                        .offset(x: max(0, min(width - thumbSize, thumbX - thumbSize / 2)))
                }
                .frame(height: 18 * s)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard effectiveDuration > 0 else { return }
                            isScrubbing = true
                            let frac = max(0.0, min(1.0, value.location.x / width))
                            scrubPreviewTime = frac * effectiveDuration
                        }
                        .onEnded { value in
                            guard effectiveDuration > 0 else {
                                isScrubbing = false
                                return
                            }
                            let frac = max(0.0, min(1.0, value.location.x / width))
                            let target = frac * effectiveDuration
                            isScrubbing = false
                            playheadTime = target
                            digitalEngine.seek(to: target)
                        }
                )
            }
            .frame(height: 18 * s)

            Text(formatTime(effectiveDuration))
                .font(.system(size: 12 * s, weight: .semibold, design: .monospaced))
                .foregroundStyle(HiFiColors.lcdTextDim)
                .monospacedDigit()
        }
        .onAppear {
            playheadTime = digitalEngine.currentTime
        }
        .onReceive(digitalEngine.currentTimePublisher) { newTime in
            if !isScrubbing {
                playheadTime = newTime
            }
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds >= 0, seconds.isFinite else { return "00:00" }
        let total = Int(seconds.rounded())
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

private struct LocalArtworkThumbnail: View {
    let url: URL?
    let size: CGFloat
    var customImage: NSImage? = nil
    var album: DigitalAlbum? = nil
    @State private var loadedImage: NSImage?

    private var decodeBucket: Int { size <= 80 ? 128 : 480 }
    private var cacheKey: String { "local|\(album?.id ?? "")|\(url?.path ?? "")|\(decodeBucket)" }

    var body: some View {
        ZStack {
            if let loadedImage = customImage ?? ThumbnailImageCache.shared.image(for: cacheKey) ?? loadedImage {
                Image(nsImage: loadedImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipped()
            } else {
                Color.black.opacity(0.26)
                Image(systemName: "opticaldisc")
                    .font(.system(size: size * 0.36))
                    .foregroundStyle(Color.white.opacity(0.35))
            }
        }
        .task(id: cacheKey) {
            if let customImage {
                ThumbnailImageCache.shared.store(customImage, for: cacheKey)
                loadedImage = customImage
                return
            }
            if let cached = ThumbnailImageCache.shared.image(for: cacheKey) {
                loadedImage = cached
                return
            }
            let maxPixelSize = decodeBucket
            let cg = await decodeThumbnail { () -> CGImage? in
                if let album, let archived = MetadataArchiveStore.shared.loadDigitalAlbumFrontCover(for: album, maxPixelSize: maxPixelSize) {
                    return archived
                }
                guard !Task.isCancelled else { return nil }
                return url.flatMap { MetadataArchiveStore.loadThumbnail(from: $0, maxPixelSize: maxPixelSize) }
            }
            guard !Task.isCancelled else { return }
            if let cg {
                let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                ThumbnailImageCache.shared.store(image, for: cacheKey)
                loadedImage = image
            }
        }
        .onChange(of: customImage) { _, image in
            if let image {
                ThumbnailImageCache.shared.store(image, for: cacheKey)
                loadedImage = image
            }
        }
    }
}

private struct NavidromeArtworkThumbnail: View {
    let albumID: String?
    let coverArtID: String?
    var customImage: NSImage? = nil
    var isEnriched: Bool = false
    var coverRevision: Int = 0
    var isConnected: Bool = true
    let navidrome: NavidromeServerManager
    let size: CGFloat

    @State private var loadedImage: NSImage?

    private var preferredImage: NSImage? {
        if let customImage { return customImage }
        if let albumID, let image = navidrome.albumFrontCovers[albumID] { return image }
        return ThumbnailImageCache.shared.image(for: fallbackLoadKey) ?? loadedImage
    }

    private var fallbackLoadKey: String {
        navidrome.thumbnailCacheKey(albumID: albumID, coverArtID: coverArtID)
    }

    private func loadImage(reload: Bool = false) async {
        if let customImage {
            loadedImage = customImage
            return
        }
        if let albumID, let image = navidrome.albumFrontCovers[albumID] {
            loadedImage = image
            return
        }
        let image = await navidrome.thumbnailImage(albumID: albumID, coverArtID: coverArtID, reload: reload)
        guard !Task.isCancelled else { return }
        loadedImage = image
    }

    var body: some View {
        ZStack {
            if let img = preferredImage {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipped()
            } else {
                Color.black.opacity(0.32)
                Image(systemName: "music.note.list")
                    .font(.system(size: size * 0.34))
                    .foregroundStyle(Color.white.opacity(0.35))
            }
        }
        .task(id: "\(fallbackLoadKey)|\(isEnriched)|\(coverRevision)|\(isConnected)") {
            await loadImage()
        }
    }
}

private struct CoverArtPickerSheet: View {
    let album: DigitalAlbum
    let saveToArchive: Bool
    let onApply: (DigitalAlbumMusicBrainzResult, Bool) -> Void
    var onUseOriginalNavidromeData: (() async throws -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var albumQuery: String
    @State private var artistQuery: String
    @State private var updateMetadataToo: Bool = false
    @State private var isSearching: Bool = false
    @State private var applyingCandidateID: String?
    @State private var isRevertingToNavidrome: Bool = false
    @State private var revertErrorMessage: String?
    @State private var candidates: [MusicBrainzCoverCandidate] = []
    @State private var hasSearchedOnce: Bool = false

    init(
        album: DigitalAlbum,
        saveToArchive: Bool = true,
        onApply: @escaping (DigitalAlbumMusicBrainzResult, Bool) -> Void,
        onUseOriginalNavidromeData: (() async throws -> Void)? = nil
    ) {
        self.album = album
        self.saveToArchive = saveToArchive
        self.onApply = onApply
        self.onUseOriginalNavidromeData = onUseOriginalNavidromeData
        _albumQuery = State(initialValue: album.title)
        _artistQuery = State(initialValue: album.artist)
    }

    private let gridColumns = [
        GridItem(.adaptive(minimum: 156, maximum: 184), spacing: 14, alignment: .top)
    ]

    private var isApplyingChanges: Bool {
        applyingCandidateID != nil || isRevertingToNavidrome
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Fetch Other Album Covers")
                        .font(.headline)
                    Text("Search MusicBrainz releases and click a cover to use for \"\(album.title)\"")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if let onUseOriginalNavidromeData {
                    Button {
                        revertToOriginalNavidromeData(using: onUseOriginalNavidromeData)
                    } label: {
                        Label("Use Original Navidrome Data", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(DigitalGlassButtonStyle(height: 22, horizontalPadding: 10, fontSize: 11))
                    .disabled(isApplyingChanges)
                    .help("Revert album metadata, track titles, and cover art to the original Navidrome server data")
                }
                Button("Close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isApplyingChanges)
            }

            HStack(spacing: 8) {
                TextField("Album title", text: $albumQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { triggerSearch() }

                TextField("Artist", text: $artistQuery)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 190)
                    .onSubmit { triggerSearch() }

                Button {
                    triggerSearch()
                } label: {
                    Label("Search", systemImage: "magnifyingglass")
                }
                .buttonStyle(DigitalGlassButtonStyle(selected: true))
                .disabled(isSearching || isApplyingChanges)
            }

            Toggle(
                "Also replace album info & track titles from selected MusicBrainz release",
                isOn: $updateMetadataToo
            )
            .font(.caption)
            .toggleStyle(.checkbox)
            .frame(maxWidth: .infinity, alignment: .leading)

            if let revertErrorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(revertErrorMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            Divider()

            ZStack {
                if isSearching && candidates.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Searching MusicBrainz & Cover Art Archive…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if hasSearchedOnce && candidates.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary)
                        Text("No alternative covers found on MusicBrainz.")
                            .font(.subheadline.weight(.medium))
                        Text("Try simplifying the album title (e.g. removing edition tags or single suffixes) and searching again.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 380)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: gridColumns, spacing: 16) {
                            ForEach(candidates) { candidate in
                                candidateCard(candidate)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                if isApplyingChanges {
                    Color.black.opacity(0.45)
                    VStack(spacing: 10) {
                        ProgressView()
                        Text(isRevertingToNavidrome
                             ? "Restoring original Navidrome metadata & cover art…"
                             : "Downloading full cover & saving to album folder…")
                            .font(.caption.weight(.medium))
                    }
                    .padding(18)
                    .background(.regularMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(18)
        .frame(width: 620, height: 540)
        .task {
            await performSearch()
        }
    }

    private func candidateCard(_ candidate: MusicBrainzCoverCandidate) -> some View {
        Button {
            applyCandidate(candidate)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: candidate.previewImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 156, height: 156)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                        )

                    if candidate.discURL != nil {
                        Label("CD Disc", systemImage: "opticaldisc")
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.ultraThinMaterial)
                            .clipShape(Capsule())
                            .padding(6)
                    }
                }

                Text(candidate.albumTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(candidate.artistName)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    if let relType = candidate.releaseType, !relType.isEmpty {
                        Text(relType)
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(releaseTypeColor(relType).opacity(0.2))
                            .foregroundStyle(releaseTypeColor(relType))
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    if let date = candidate.releaseDate, !date.isEmpty {
                        Text(String(date.prefix(4)))
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    if candidate.trackCount > 0 {
                        Text("· \(candidate.trackCount) trk")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                }

                if let format = candidate.mediaFormat {
                    Text(format + (candidate.country.map { " (\($0))" } ?? ""))
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(8)
            .background(Color.black.opacity(0.22))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(isApplyingChanges)
    }

    private func releaseTypeColor(_ type: String) -> Color {
        if type.hasPrefix("Album") {
            return HiFiColors.ledGreen
        } else if type.hasPrefix("Single") {
            return .orange
        }
        return .blue
    }

    private func triggerSearch() {
        Task { await performSearch() }
    }

    private func performSearch() async {
        isSearching = true
        let results = await CDOnlineArtworkService.shared.fetchAlternativeCoverCandidates(
            for: album,
            albumQueryOverride: albumQuery,
            artistQueryOverride: artistQuery
        )
        candidates = results
        hasSearchedOnce = true
        isSearching = false
    }

    private func revertToOriginalNavidromeData(using action: @escaping () async throws -> Void) {
        isRevertingToNavidrome = true
        revertErrorMessage = nil
        Task {
            do {
                try await action()
                isRevertingToNavidrome = false
                dismiss()
            } catch {
                isRevertingToNavidrome = false
                revertErrorMessage = error.localizedDescription
            }
        }
    }

    private func applyCandidate(_ candidate: MusicBrainzCoverCandidate) {
        applyingCandidateID = candidate.id
        revertErrorMessage = nil
        let updateMeta = updateMetadataToo
        Task {
            let mbResult = await CDOnlineArtworkService.shared.applySelectedCoverCandidate(
                candidate,
                to: album,
                updateMetadata: updateMeta,
                saveToArchive: saveToArchive
            )
            onApply(mbResult, updateMeta)
            applyingCandidateID = nil
            dismiss()
        }
    }
}

/// Continuously rotates the peeking CD disc while digital playback is active,
/// preserving its current angle when paused or stopped.
private struct SpinningDiscView: View, Equatable {
    let image: NSImage
    let diameter: CGFloat
    let isSpinning: Bool

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.image === rhs.image && lhs.diameter == rhs.diameter && lhs.isSpinning == rhs.isSpinning
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.black)
                .frame(width: diameter - 2, height: diameter - 2)
                .shadow(color: .black.opacity(0.45), radius: 4, x: 2, y: 1)
            CoreAnimationDisc(image: image, isSpinning: isSpinning)
                .frame(width: diameter, height: diameter)
                .allowsHitTesting(false)
        }
    }
}

private struct CoreAnimationDisc: NSViewRepresentable {
    let image: NSImage
    let isSpinning: Bool

    func makeNSView(context: Context) -> DigitalSpinningDiscNSView {
        let view = DigitalSpinningDiscNSView()
        view.update(image: image, isSpinning: isSpinning)
        return view
    }

    func updateNSView(_ view: DigitalSpinningDiscNSView, context: Context) {
        view.update(image: image, isSpinning: isSpinning)
    }

    static func dismantleNSView(_ view: DigitalSpinningDiscNSView, coordinator: ()) {
        view.discLayer.removeAllAnimations()
    }
}

/// The render server advances rotation; SwiftUI/AppKit receive no per-frame callbacks.
/// Internal visibility allows deterministic tests of layer timing without a running display.
final class DigitalSpinningDiscNSView: NSView {
    let discLayer = CALayer()
    private var displayedImage: NSImage?
    private static let rotationKey = "discRotation"

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.isGeometryFlipped = true
        discLayer.contentsGravity = .resizeAspect
        discLayer.masksToBounds = true
        layer?.addSublayer(discLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Do not set frame on a layer with an animated transform.
        discLayer.bounds = CGRect(origin: .zero, size: bounds.size)
        discLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        discLayer.cornerRadius = min(bounds.width, bounds.height) / 2
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        viewDidChangeBackingProperties()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        discLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    func update(image: NSImage, isSpinning: Bool, mediaTime: CFTimeInterval = CACurrentMediaTime()) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if displayedImage !== image {
            displayedImage = image
            discLayer.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            discLayer.removeAllAnimations()
            discLayer.transform = CATransform3DIdentity
            discLayer.speed = 1
            discLayer.timeOffset = 0
            discLayer.beginTime = mediaTime
            let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
            rotation.fromValue = 0.0
            rotation.toValue = 2 * Double.pi
            rotation.duration = 4.0
            rotation.repeatCount = .infinity
            rotation.isRemovedOnCompletion = false
            rotation.timingFunction = CAMediaTimingFunction(name: .linear)
            discLayer.add(rotation, forKey: Self.rotationKey)
        }

        if !isSpinning && discLayer.speed != 0 {
            let pausedTime = discLayer.convertTime(mediaTime, from: nil)
            discLayer.speed = 0
            discLayer.timeOffset = pausedTime
        } else if isSpinning && discLayer.speed == 0 {
            let pausedTime = discLayer.timeOffset
            discLayer.speed = 1
            discLayer.timeOffset = 0
            discLayer.beginTime = 0
            discLayer.beginTime = discLayer.convertTime(mediaTime, from: nil) - pausedTime
        }
    }
}

/// ImageIO is synchronous once entered; cancellation prevents queued work and discards late results.
private func decodeThumbnail(_ operation: @escaping @Sendable () -> CGImage?) async -> CGImage? {
    guard !Task.isCancelled else { return nil }
    let worker = Task.detached(priority: .utility) {
        guard !Task.isCancelled else { return nil as CGImage? }
        return operation()
    }
    return await withTaskCancellationHandler {
        let image = await worker.value
        return Task.isCancelled ? nil : image
    } onCancel: {
        worker.cancel()
    }
}

private struct DigitalPlaylistMenuTarget: Equatable {
    let id: UUID
    let name: String
}

private enum DigitalRowFormatters {
    @MainActor
    static let relativeDateFormatter = RelativeDateTimeFormatter()
}

private struct TrackRowPopoverMenuButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PopoverMenuRowView(configuration: configuration)
    }

    private struct PopoverMenuRowView: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isHovered ? Color.white : Color.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(
                            configuration.isPressed
                                ? Color.accentColor.opacity(0.85)
                                : (isHovered ? Color.accentColor : Color.clear)
                        )
                )
                .contentShape(Rectangle())
                .onHover { hovering in
                    isHovered = hovering
                }
        }
    }
}

private struct DigitalTrackRowView<MenuContent: View>: View, Equatable {
    let track: DigitalTrack
    let index: Int
    var rankNumber: Int? = nil
    let isActive: Bool
    let playlistSignature: [String]
    var playlistTargets: [DigitalPlaylistMenuTarget] = []
    var downloadState: TrackDownloadState = .notDownloaded
    var isConnected: Bool = false
    var useLCDStyle: Bool = false
    var sourceBadgeLabel: String? = nil
    var useAlbumSubtitle: Bool = false
    let onPlay: () -> Void
    var onRate: ((Int) -> Void)? = nil
    var onDownload: (() -> Void)? = nil
    var onCancelDownload: (() -> Void)? = nil
    var onRemoveDownload: (() -> Void)? = nil
    var onNewPlaylist: (() -> Void)? = nil
    var onAddToPlaylist: ((UUID) -> Void)? = nil
    @ViewBuilder let playlistMenu: () -> MenuContent

    @State private var isPlaylistPopoverPresented: Bool = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.track == rhs.track
            && lhs.index == rhs.index
            && lhs.rankNumber == rhs.rankNumber
            && lhs.isActive == rhs.isActive
            && lhs.downloadState == rhs.downloadState
            && lhs.isConnected == rhs.isConnected
            && lhs.useLCDStyle == rhs.useLCDStyle
            && lhs.sourceBadgeLabel == rhs.sourceBadgeLabel
            && lhs.useAlbumSubtitle == rhs.useAlbumSubtitle
            && lhs.playlistSignature == rhs.playlistSignature
    }

    private var isNavidromeTrack: Bool {
        if case .navidrome = track.source { return true }
        return false
    }

    private var subtitleText: String {
        if useAlbumSubtitle, !track.album.isEmpty {
            return "\(track.artist) · \(track.album)"
        }
        return "\(track.artist) · \(track.audioQualitySummary)"
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                onPlay()
            } label: {
                HStack(spacing: 10) {
                    Text(rankNumber.map { "#\($0)" } ?? String(format: "%02d", track.trackNumber))
                        .font(.system(size: 12, weight: rankNumber != nil ? .bold : .regular, design: .monospaced))
                        .foregroundStyle(
                            useLCDStyle
                                ? (isActive ? HiFiColors.lcdText : HiFiColors.lcdTextDim)
                                : (isActive ? Color.white : .secondary)
                        )
                        .frame(width: rankNumber != nil ? 34 : 30, alignment: .trailing)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.system(size: 13, weight: isActive ? .bold : .medium))
                            .foregroundStyle(
                                useLCDStyle
                                    ? (isActive ? HiFiColors.lcdText : HiFiColors.lcdText.opacity(0.88))
                                    : (isActive ? Color.white : .primary)
                            )
                            .lineLimit(1)
                        Text(subtitleText)
                            .font(.system(size: 11))
                            .foregroundStyle(
                                useLCDStyle
                                    ? (isActive ? HiFiColors.lcdText.opacity(0.78) : HiFiColors.lcdTextDim)
                                    : (isActive ? Color.white.opacity(0.78) : .secondary)
                            )
                            .lineLimit(1)
                    }

                    Spacer()

                    Group {
                        if track.playCount > 0 {
                            Text("▶ \(track.playCount)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(
                                    useLCDStyle
                                        ? (isActive ? HiFiColors.lcdText : HiFiColors.lcdTextDim)
                                        : (isActive ? Color.white.opacity(0.92) : .secondary)
                                )
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    useLCDStyle
                                        ? HiFiColors.lcdText.opacity(isActive ? 0.16 : 0.08)
                                        : Color.white.opacity(isActive ? 0.14 : 0.07),
                                    in: RoundedRectangle(cornerRadius: useLCDStyle ? 3 : 8)
                                )
                                .monospacedDigit()
                                .help(track.lastPlayed.map { "Played \(track.playCount) time(s) · Last: \(DigitalRowFormatters.relativeDateFormatter.localizedString(for: $0, relativeTo: Date()))" } ?? "Played \(track.playCount) time(s)")
                        }
                    }
                    .frame(width: 54, alignment: .trailing)

                    if let sourceBadgeLabel {
                        Text(sourceBadgeLabel)
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(useLCDStyle ? HiFiColors.lcdTextDim : Color.white.opacity(0.72))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(
                                useLCDStyle ? HiFiColors.lcdText.opacity(0.08) : Color.white.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 3)
                            )
                            .frame(width: 56, alignment: .center)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Group {
                if isNavidromeTrack, let onRate {
                    StarRatingView(rating: track.userRating, compact: true, onLCD: useLCDStyle, onRate: onRate)
                }
            }
            .frame(width: 70, alignment: .center)

            Group {
                if isNavidromeTrack, let onDownload, let onCancelDownload, let onRemoveDownload {
                    TrackDownloadControl(
                        state: downloadState,
                        isConnected: isConnected,
                        useLCDStyle: useLCDStyle,
                        onDownload: onDownload,
                        onCancel: onCancelDownload,
                        onRemove: onRemoveDownload
                    )
                }
            }
            .frame(width: 24, alignment: .center)

            Text(track.formattedDuration)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(
                    useLCDStyle
                        ? (isActive ? HiFiColors.lcdText : HiFiColors.lcdTextDim)
                        : (isActive ? Color.white.opacity(0.90) : .secondary)
                )
                .frame(width: 48, alignment: .trailing)
                .monospacedDigit()

            Button {
                isPlaylistPopoverPresented.toggle()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(useLCDStyle ? HiFiColors.lcdText.opacity(0.85) : Color.white.opacity(0.62))
                    .frame(width: 24, height: 24)
                    .background(
                        useLCDStyle ? HiFiColors.lcdText.opacity(0.09) : Color.white.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 4)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(useLCDStyle ? HiFiColors.lcdText.opacity(0.18) : Color.clear, lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)
            .help("Add track to playlist")
            .popover(isPresented: $isPlaylistPopoverPresented, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Button {
                        isPlaylistPopoverPresented = false
                        onNewPlaylist?()
                    } label: {
                        Label("New Playlist…", systemImage: "plus")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if !playlistTargets.isEmpty {
                        Divider()
                            .padding(.vertical, 2)
                        ForEach(playlistTargets, id: \.id) { target in
                            Button {
                                isPlaylistPopoverPresented = false
                                onAddToPlaylist?(target.id)
                            } label: {
                                Label(target.name, systemImage: "music.note.list")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                .buttonStyle(TrackRowPopoverMenuButtonStyle())
                .padding(6)
                .frame(minWidth: 170)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 54)
        .background(
            useLCDStyle
                ? HiFiColors.lcdText.opacity(isActive ? 0.17 : 0.045)
                : (isActive ? Color.white.opacity(0.20) : Color.black.opacity(0.18))
        )
        .clipShape(RoundedRectangle(cornerRadius: useLCDStyle ? 4 : 5))
        .overlay(
            RoundedRectangle(cornerRadius: useLCDStyle ? 4 : 5)
                .strokeBorder(
                    useLCDStyle
                        ? HiFiColors.lcdText.opacity(isActive ? 0.38 : 0.09)
                        : (isActive ? Color.white.opacity(0.32) : Color.clear),
                    lineWidth: (useLCDStyle && !isActive) ? 0.5 : 0.75
                )
        )
        .contextMenu {
            Button {
                onPlay()
            } label: {
                Label("Play Track", systemImage: "play.fill")
            }
            if isNavidromeTrack, let onRate {
                Menu("Rate Song") {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            onRate(track.userRating == star ? 0 : star)
                        } label: {
                            Label("\(star) Star\(star == 1 ? "" : "s")", systemImage: star <= track.userRating ? "star.fill" : "star")
                        }
                    }
                    if track.userRating > 0 {
                        Divider()
                        Button("Clear Rating") {
                            onRate(0)
                        }
                    }
                }
            }
            if isNavidromeTrack, let onDownload, let onCancelDownload, let onRemoveDownload {
                switch downloadState {
                case .notDownloaded, .failed:
                    Button {
                        onDownload()
                    } label: {
                        Label("Download for Offline", systemImage: "arrow.down.circle")
                    }
                    .disabled(!isConnected)
                case .queued, .downloading:
                    Button {
                        onCancelDownload()
                    } label: {
                        Label("Cancel Download", systemImage: "xmark.circle")
                    }
                case .downloaded:
                    Button(role: .destructive) {
                        onRemoveDownload()
                    } label: {
                        Label("Remove Download", systemImage: "trash")
                    }
                }
            }
            Menu("Add to Playlist") {
                playlistMenu()
            }
        }
    }
}

/// Interactive 1–5 star rating control matching Navidrome's web rating behavior
/// (clicking the active star clears rating back to 0).
private struct StarRatingView: View {
    let rating: Int
    var compact: Bool = false
    var onLCD: Bool = false
    let onRate: (Int) -> Void

    @State private var hoverStar: Int?

    var body: some View {
        let displayRating = hoverStar ?? rating
        HStack(spacing: compact ? 1.5 : 3) {
            ForEach(1...5, id: \.self) { star in
                let isFilled = star <= displayRating
                Button {
                    onRate(rating == star ? 0 : star)
                } label: {
                    Image(systemName: isFilled ? "star.fill" : "star")
                        .font(.system(size: compact ? 10 : 12.5, weight: .medium))
                        .foregroundStyle(
                            isFilled
                                ? (onLCD ? HiFiColors.lcdText : Color.yellow.opacity(0.95))
                                : (onLCD ? HiFiColors.lcdTextDim.opacity(0.55) : Color.white.opacity(0.32))
                        )
                        .frame(width: compact ? 12 : 15, height: compact ? 16 : 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoverStar = hovering ? star : (hoverStar == star ? nil : hoverStar)
                }
            }
        }
        .accessibilityLabel("Rating \(rating) of 5 stars")
        .help(rating > 0 ? "Rated \(rating)/5 (click active star to clear)" : "Rate 1–5 stars")
    }
}

/// Apple Music-style per-track offline download button: download, circular progress + cancel, or remove menu.
private struct TrackDownloadControl: View {
    let state: TrackDownloadState
    let isConnected: Bool
    var useLCDStyle: Bool = false
    let onDownload: () -> Void
    let onCancel: () -> Void
    let onRemove: () -> Void

    private var activeSymbolTint: Color {
        useLCDStyle ? HiFiColors.lcdText.opacity(0.85) : Color.white.opacity(0.68)
    }

    private var disabledSymbolTint: Color {
        useLCDStyle ? HiFiColors.lcdTextDim.opacity(0.45) : Color.white.opacity(0.28)
    }

    var body: some View {
        switch state {
        case .notDownloaded:
            Button(action: onDownload) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isConnected ? activeSymbolTint : disabledSymbolTint)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .disabled(!isConnected)
            .help(isConnected ? "Download song for offline playback" : "Connect to Navidrome to download")

        case .failed(let message):
            Button(action: onDownload) {
                Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(useLCDStyle ? Color(red: 0.65, green: 0.28, blue: 0.04) : Color.orange)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .disabled(!isConnected)
            .help("Download failed: \(message). Click to retry.")

        case .queued:
            Button(action: onCancel) {
                ZStack {
                    ProgressView()
                        .controlSize(.mini)
                    Image(systemName: "xmark")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(useLCDStyle ? HiFiColors.lcdText : .white.opacity(0.8))
                }
                .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("Queued for download (click to cancel)")

        case .downloading(let progress):
            Button(action: onCancel) {
                ZStack {
                    Circle()
                        .stroke(useLCDStyle ? HiFiColors.lcdText.opacity(0.20) : Color.white.opacity(0.20), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: max(0.05, progress))
                        .stroke(useLCDStyle ? HiFiColors.lcdText : Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    RoundedRectangle(cornerRadius: 1)
                        .fill(useLCDStyle ? HiFiColors.lcdText.opacity(0.85) : Color.white.opacity(0.85))
                        .frame(width: 6, height: 6)
                }
                .frame(width: 15, height: 15)
                .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("Downloading \(Int((progress * 100).rounded()))% — click to cancel")

        case .downloaded(let fileSizeBytes):
            Menu {
                Text("Downloaded · \(ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file))")
                Divider()
                Button(role: .destructive, action: onRemove) {
                    Label("Remove Download", systemImage: "trash")
                }
            } label: {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(useLCDStyle ? Color(red: 0.08, green: 0.36, blue: 0.14) : Color.green.opacity(0.92))
                    .frame(width: 22, height: 22)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Downloaded offline (\(ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file))). Click to remove.")
        }
    }
}

/// Compact pill button styled for use inside the sage-green backlit LCD display.
private struct LCDPillButtonStyle: ButtonStyle {
    var isSelected: Bool = false
    @Environment(\.christmasThemeEnabled) private var isChristmasTheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(HiFiColors.lcdText)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                HiFiColors.lcdText.opacity(configuration.isPressed ? 0.24 : (isSelected ? 0.16 : 0.09)),
                in: RoundedRectangle(cornerRadius: 3.5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 3.5)
                    .strokeBorder(HiFiColors.lcdText.opacity(isSelected ? 0.38 : 0.22), lineWidth: 0.75)
            )
            .overlay {
                if isChristmasTheme {
                    FittedButtonSnowCapView(
                        shape: RoundedRectangle(cornerRadius: 3.5).inset(by: 0.75),
                        height: 4.5,
                        seed: isSelected ? 7 : 3
                    )
                }
            }
            .contentShape(Rectangle())
    }
}

/// Apple Music-style album-level download bar control for inline album details.
private struct AlbumDownloadControl: View {
    let state: AlbumDownloadState
    let isConnected: Bool
    var useLCDStyle: Bool = false
    let onDownload: () -> Void
    let onCancel: () -> Void
    let onRemove: () -> Void

    var body: some View {
        switch state {
        case .notDownloaded:
            if useLCDStyle {
                Button(action: onDownload) {
                    Label("Download Album", systemImage: "arrow.down.circle")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                }
                .buttonStyle(LCDPillButtonStyle())
                .controlSize(.small)
                .disabled(!isConnected)
            } else {
                Button(action: onDownload) {
                    Label("Download Album", systemImage: "arrow.down.circle")
                        .font(.system(size: 11))
                }
                .buttonStyle(DigitalGlassButtonStyle(darkSocket: true))
                .controlSize(.small)
                .disabled(!isConnected)
            }

        case .downloading(let completed, let total, let progress):
            HStack(spacing: 6) {
                ProgressView(value: progress)
                    .frame(width: 54)
                Text("\(completed)/\(total)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(useLCDStyle ? HiFiColors.lcdText : .primary)
                    .monospacedDigit()
                Button(action: onCancel) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(useLCDStyle ? HiFiColors.lcdText : .primary)
                }
                .buttonStyle(.plain)
                .help("Cancel album download")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(useLCDStyle ? HiFiColors.lcdText.opacity(0.10) : Color.white.opacity(0.09), in: Capsule())

        case .partiallyDownloaded(let downloadedCount, let totalCount, let totalBytes):
            HStack(spacing: 6) {
                if useLCDStyle {
                    Button(action: onDownload) {
                        Label("Download (\(downloadedCount)/\(totalCount))", systemImage: "arrow.down.circle")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                    .buttonStyle(LCDPillButtonStyle())
                    .controlSize(.small)
                    .disabled(!isConnected)

                    Button(role: .destructive, action: onRemove) {
                        Label("Remove", systemImage: "trash")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                    .buttonStyle(LCDPillButtonStyle())
                    .controlSize(.small)
                    .help("Remove \(downloadedCount) downloaded tracks (\(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)))")
                } else {
                    Button(action: onDownload) {
                        Label("Download (\(downloadedCount)/\(totalCount))", systemImage: "arrow.down.circle")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(DigitalGlassButtonStyle(darkSocket: true))
                    .controlSize(.small)
                    .disabled(!isConnected)

                    Button(role: .destructive, action: onRemove) {
                        Label("Remove", systemImage: "trash")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(DigitalGlassButtonStyle(darkSocket: true))
                    .controlSize(.small)
                    .help("Remove \(downloadedCount) downloaded tracks (\(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)))")
                }
            }

        case .downloaded(let totalBytes):
            if useLCDStyle {
                Menu {
                    Text("Downloaded · \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))")
                    Divider()
                    Button(role: .destructive, action: onRemove) {
                        Label("Remove Album Download", systemImage: "trash")
                    }
                } label: {
                    Label(
                        "Downloaded · \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))",
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                }
                .buttonStyle(LCDPillButtonStyle())
                .controlSize(.small)
            } else {
                Menu {
                    Text("Downloaded · \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))")
                    Divider()
                    Button(role: .destructive, action: onRemove) {
                        Label("Remove Album Download", systemImage: "trash")
                    }
                } label: {
                    Label(
                        "Downloaded · \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))",
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(DigitalGlassButtonStyle(darkSocket: true))
                .controlSize(.small)
            }
        }
    }
}

// MARK: - High-Performance Virtualized Track Table (AppKit NSTableView Recycling)

@MainActor
private enum TrackTableAssets {
    static let rowCellID = NSUserInterfaceItemIdentifier("VirtualTrackTableCell")

    static let trackNumFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let trackNumBoldFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)
    static let titleFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let titleBoldFont = NSFont.systemFont(ofSize: 13, weight: .bold)
    static let subtitleFont = NSFont.systemFont(ofSize: 11, weight: .regular)
    static let playCountFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
    static let sourceBadgeFont = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold)
    static let durationFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)

    static let artworkPlaceholderTrackImage: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        let img = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        return img
    }()

    static let artworkPlaceholderDiscImage: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        let img = NSImage(systemSymbolName: "opticaldisc", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        return img
    }()

    static let starFilledImage: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
        let img = NSImage(systemSymbolName: "star.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        return img
    }()

    static let starEmptyImage: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
        let img = NSImage(systemSymbolName: "star", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        return img
    }()

    static let plusImage: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        let img = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        return img
    }()

    static let downloadArrowImage: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
        let img = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        return img
    }()

    static let downloadFailedImage: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        let img = NSImage(systemSymbolName: "exclamationmark.arrow.triangle.2.circlepath", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        return img
    }()

    static let downloadedImage: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
        let img = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        return img
    }()

    static let queuedXImage: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 7, weight: .bold)
        let img = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        return img
    }()

    static let twoDigitStrings: [String] = (0..<100).map { String(format: "%02d", $0) }

    static let activeBackgroundCG = NSColor.white.withAlphaComponent(0.20).cgColor
    static let inactiveBackgroundCG = NSColor.black.withAlphaComponent(0.18).cgColor
    static let activeBorderCG = NSColor.white.withAlphaComponent(0.32).cgColor
    static let playPillActiveCG = NSColor.white.withAlphaComponent(0.14).cgColor
    static let playPillInactiveCG = NSColor.white.withAlphaComponent(0.07).cgColor
    static let plusButtonBgCG = NSColor.white.withAlphaComponent(0.06).cgColor
    static let white78 = NSColor.white.withAlphaComponent(0.78)
    static let white90 = NSColor.white.withAlphaComponent(0.90)
    static let white92 = NSColor.white.withAlphaComponent(0.92)
    static let white62 = NSColor.white.withAlphaComponent(0.62)
    static let starFilledColor = NSColor.systemYellow.withAlphaComponent(0.95)
    static let starEmptyColor = NSColor.white.withAlphaComponent(0.32)
    static let downloadIdleConnected = NSColor.white.withAlphaComponent(0.68)
    static let downloadIdleDisconnected = NSColor.white.withAlphaComponent(0.28)
    static let downloadGreen = NSColor.systemGreen.withAlphaComponent(0.92)
    static let downloadQueuedX = NSColor.white.withAlphaComponent(0.80)
    static let ringTrackDarkCG = NSColor.white.withAlphaComponent(0.20).cgColor
    static let ringProgressDarkCG = NSColor.controlAccentColor.cgColor
    static let stopSquareDarkCG = NSColor.white.withAlphaComponent(0.85).cgColor

    // Sage-green backlit LCD palette matching sidebarPanel & DigitalNowPlayingDeckView
    static let lcdTextNS = NSColor(red: 0.118, green: 0.149, blue: 0.102, alpha: 1)
    static let lcdText85NS = lcdTextNS.withAlphaComponent(0.85)
    static let lcdText75NS = lcdTextNS.withAlphaComponent(0.75)
    static let lcdTextDimNS = NSColor(red: 0.353, green: 0.396, blue: 0.325, alpha: 1)
    static let lcdTextDim45NS = lcdTextDimNS.withAlphaComponent(0.45)
    static let lcdTextDim55NS = lcdTextDimNS.withAlphaComponent(0.55)
    static let lcdActiveBackgroundCG = lcdTextNS.withAlphaComponent(0.17).cgColor
    static let lcdInactiveBackgroundCG = lcdTextNS.withAlphaComponent(0.045).cgColor
    static let lcdActiveBorderCG = lcdTextNS.withAlphaComponent(0.38).cgColor
    static let lcdInactiveBorderCG = lcdTextNS.withAlphaComponent(0.09).cgColor
    static let lcdPlayPillActiveCG = lcdTextNS.withAlphaComponent(0.16).cgColor
    static let lcdPlayPillInactiveCG = lcdTextNS.withAlphaComponent(0.08).cgColor
    static let lcdPlusButtonBgCG = lcdTextNS.withAlphaComponent(0.09).cgColor
    static let lcdPlusButtonBorderCG = lcdTextNS.withAlphaComponent(0.18).cgColor
    static let lcdDownloadGreenNS = NSColor(red: 0.08, green: 0.36, blue: 0.14, alpha: 1)
    static let lcdDownloadFailedNS = NSColor(red: 0.65, green: 0.28, blue: 0.04, alpha: 1)
    static let lcdRingTrackCG = lcdTextNS.withAlphaComponent(0.20).cgColor
    static let lcdRingProgressCG = lcdTextNS.cgColor
    static let lcdStopSquareCG = lcdTextNS.withAlphaComponent(0.85).cgColor
}

@MainActor
private protocol TrackCellActionDelegate: AnyObject {
    func didClickPlay(at row: Int)
    func didRate(at row: Int, rating: Int)
    func didTriggerDownload(at row: Int)
    func didCancelDownload(at row: Int)
    func didRemoveDownload(at row: Int)
    func didRequestNewPlaylist(at row: Int)
    func didAddToPlaylist(at row: Int, playlistID: UUID)
    func playlistTargetsForMenu() -> [DigitalPlaylistMenuTarget]
}

private struct VirtualTrackTableView: NSViewRepresentable {
    struct DownloadFingerprint: Equatable {
        let downloadedCount: Int
        let activeCount: Int
        let queuedCount: Int
        let errorCount: Int
    }

    let tracks: [DigitalTrack]
    let activeTrackID: String?
    let isConnected: Bool
    let playlistTargets: [DigitalPlaylistMenuTarget]
    let offlineDownloads: OfflineDownloadManager
    let navidrome: NavidromeServerManager
    let localLibrary: LocalMusicLibraryManager
    var artworkVersion: Int = 0
    var showRankNumbers: Bool = false
    var bottomInset: CGFloat = 0
    var useLCDStyle: Bool = false
    let onPlay: ([DigitalTrack], Int) -> Void
    let onRate: (DigitalTrack, Int) -> Void
    let onDownload: (DigitalTrack) -> Void
    let onCancelDownload: (String) -> Void
    let onRemoveDownload: (String) -> Void
    let onNewPlaylist: (DigitalTrack) -> Void
    let onAddToPlaylist: (DigitalTrack, UUID) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.borderType = .noBorder
        scrollView.appearance = NSAppearance(named: useLCDStyle ? .aqua : .darkAqua)
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        scrollView.contentView.drawsBackground = false

        let tableView = TrackNSTableView()
        tableView.style = .fullWidth
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.selectionHighlightStyle = .none
        tableView.gridStyleMask = []
        tableView.rowHeight = 54
        tableView.intercellSpacing = NSSize(width: 0, height: 4)
        tableView.usesAutomaticRowHeights = false
        tableView.floatsGroupRows = false
        tableView.focusRingType = .none
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("TrackColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let coordinator = context.coordinator
        coordinator.tableView = tableView
        tableView.dataSource = coordinator
        tableView.delegate = coordinator

        let contextMenu = NSMenu()
        contextMenu.autoenablesItems = false
        contextMenu.delegate = coordinator
        tableView.menu = contextMenu

        coordinator.syncFromParent(self, isInitial: true)

        scrollView.documentView = tableView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let desiredAppearance: NSAppearance.Name = useLCDStyle ? .aqua : .darkAqua
        if scrollView.appearance?.name != desiredAppearance {
            scrollView.appearance = NSAppearance(named: desiredAppearance)
        }
        if abs(scrollView.contentInsets.bottom - bottomInset) > 0.5 {
            scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        }
        context.coordinator.syncFromParent(self, isInitial: false)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, TrackCellActionDelegate {
        var parent: VirtualTrackTableView
        weak var tableView: NSTableView?

        var tracks: [DigitalTrack] = []
        private var rowIndexByTrackID: [String: Int] = [:]
        private var lastBufferAddress: UnsafePointer<DigitalTrack>?
        private var lastTracksCount: Int = -1
        private var lastActiveTrackID: String?
        private var lastIsConnected: Bool = false
        private var lastPlaylistTargets: [DigitalPlaylistMenuTarget] = []
        private var lastShowRankNumbers: Bool = false
        private var lastUseLCDStyle: Bool = false
        private var lastArtworkVersion: Int = -1
        private var lastDownloadFingerprint = DownloadFingerprint(downloadedCount: -1, activeCount: -1, queuedCount: -1, errorCount: -1)

        init(parent: VirtualTrackTableView) {
            self.parent = parent
        }

        func syncFromParent(_ newParent: VirtualTrackTableView, isInitial: Bool) {
            self.parent = newParent

            let newAddress = newParent.tracks.withUnsafeBufferPointer { $0.baseAddress }
            let newCount = newParent.tracks.count
            let isSameBuffer = !isInitial
                && newCount == lastTracksCount
                && ((newAddress != nil && newAddress == lastBufferAddress) || (newCount == 0 && lastTracksCount == 0))
            let isSameSmallArray = !isInitial
                && !isSameBuffer
                && newCount == lastTracksCount
                && newCount <= 500
                && newParent.tracks == tracks

            let tracksChanged = isInitial || (!isSameBuffer && !isSameSmallArray)
            let rankChanged = isInitial || newParent.showRankNumbers != lastShowRankNumbers
            let styleChanged = isInitial || newParent.useLCDStyle != lastUseLCDStyle
            let artworkChanged = isInitial || newParent.artworkVersion != lastArtworkVersion
            let activeChanged = !isInitial && newParent.activeTrackID != lastActiveTrackID
            let connectionChanged = !isInitial && newParent.isConnected != lastIsConnected
            let playlistsChanged = !isInitial && newParent.playlistTargets != lastPlaylistTargets

            let fingerprint = DownloadFingerprint(
                downloadedCount: newParent.offlineDownloads.recordsByTrackID.count,
                activeCount: newParent.offlineDownloads.activeTrackIDs.count,
                queuedCount: newParent.offlineDownloads.queuedTrackIDs.count,
                errorCount: newParent.offlineDownloads.errorsByTrackID.count
            )
            let downloadsChanged = isInitial
                || fingerprint != lastDownloadFingerprint
                || fingerprint.activeCount > 0

            let previousActiveID = lastActiveTrackID
            lastActiveTrackID = newParent.activeTrackID
            lastIsConnected = newParent.isConnected
            lastPlaylistTargets = newParent.playlistTargets
            lastShowRankNumbers = newParent.showRankNumbers
            lastUseLCDStyle = newParent.useLCDStyle
            lastArtworkVersion = newParent.artworkVersion
            lastDownloadFingerprint = fingerprint

            if tracksChanged {
                tracks = newParent.tracks
                lastBufferAddress = newAddress
                lastTracksCount = newCount
                var indexMap: [String: Int] = Dictionary(minimumCapacity: newCount)
                for (idx, track) in tracks.enumerated() {
                    indexMap[track.id] = idx
                }
                rowIndexByTrackID = indexMap
                tableView?.reloadData()
                return
            }

            if rankChanged || styleChanged || connectionChanged || playlistsChanged || downloadsChanged || artworkChanged {
                reconfigureVisibleRows()
            } else if activeChanged {
                if let previousActiveID, let oldRow = rowIndexByTrackID[previousActiveID] {
                    reconfigureRowIfVisible(oldRow)
                }
                if let newActiveID = newParent.activeTrackID, let newRow = rowIndexByTrackID[newActiveID] {
                    reconfigureRowIfVisible(newRow)
                }
            }
        }

        private func reconfigureVisibleRows() {
            guard let tableView else { return }
            let visibleRange = tableView.rows(in: tableView.visibleRect)
            guard visibleRange.length > 0 else { return }
            let start = max(0, visibleRange.location)
            let end = min(tracks.count, visibleRange.location + visibleRange.length)
            for row in start..<end {
                reconfigureRowIfVisible(row)
            }
        }

        private func reconfigureRowIfVisible(_ row: Int) {
            guard let tableView, row >= 0, row < tracks.count else { return }
            guard let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? TrackTableCellView else {
                return
            }
            configureCell(cell, at: row)
        }

        private func configureCell(_ cell: TrackTableCellView, at row: Int) {
            let track = tracks[row]
            let isNavidrome: Bool = {
                if case .navidrome = track.source { return true }
                return false
            }()
            let downloadState: TrackDownloadState = isNavidrome
                ? parent.offlineDownloads.state(forTrackID: track.id)
                : .notDownloaded
            cell.configure(
                track: track,
                rowIndex: row,
                rankNumber: parent.showRankNumbers ? (row + 1) : nil,
                isActive: parent.activeTrackID == track.id,
                isNavidrome: isNavidrome,
                downloadState: downloadState,
                isConnected: parent.isConnected,
                useLCDStyle: parent.useLCDStyle,
                artworkVersion: parent.artworkVersion,
                navidrome: parent.navidrome,
                localLibrary: parent.localLibrary,
                actionDelegate: self
            )
        }

        // MARK: NSTableViewDataSource & NSTableViewDelegate

        func numberOfRows(in tableView: NSTableView) -> Int {
            tracks.count
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let id = NSUserInterfaceItemIdentifier("VirtualTrackTableRowView")
            if let existing = tableView.makeView(withIdentifier: id, owner: self) as? TrackTableRowView {
                return existing
            }
            let rowView = TrackTableRowView()
            rowView.identifier = id
            return rowView
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0, row < tracks.count else { return nil }
            let cell: TrackTableCellView
            if let reused = tableView.makeView(withIdentifier: TrackTableAssets.rowCellID, owner: self) as? TrackTableCellView {
                cell = reused
            } else {
                cell = TrackTableCellView()
                cell.identifier = TrackTableAssets.rowCellID
            }
            configureCell(cell, at: row)
            return cell
        }

        // MARK: TrackCellActionDelegate

        func didClickPlay(at row: Int) {
            guard row >= 0, row < tracks.count else { return }
            parent.onPlay(tracks, row)
        }

        func didRate(at row: Int, rating: Int) {
            guard row >= 0, row < tracks.count else { return }
            parent.onRate(tracks[row], rating)
        }

        func didTriggerDownload(at row: Int) {
            guard row >= 0, row < tracks.count else { return }
            parent.onDownload(tracks[row])
        }

        func didCancelDownload(at row: Int) {
            guard row >= 0, row < tracks.count else { return }
            parent.onCancelDownload(tracks[row].id)
        }

        func didRemoveDownload(at row: Int) {
            guard row >= 0, row < tracks.count else { return }
            parent.onRemoveDownload(tracks[row].id)
        }

        func didRequestNewPlaylist(at row: Int) {
            guard row >= 0, row < tracks.count else { return }
            parent.onNewPlaylist(tracks[row])
        }

        func didAddToPlaylist(at row: Int, playlistID: UUID) {
            guard row >= 0, row < tracks.count else { return }
            parent.onAddToPlaylist(tracks[row], playlistID)
        }

        func playlistTargetsForMenu() -> [DigitalPlaylistMenuTarget] {
            parent.playlistTargets
        }

        // MARK: NSMenuDelegate (Lazy Right-Click Context Menu)

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let tableView else { return }
            let row = tableView.clickedRow
            guard row >= 0, row < tracks.count else { return }
            let track = tracks[row]
            let isNavidrome: Bool = {
                if case .navidrome = track.source { return true }
                return false
            }()

            let playItem = NSMenuItem(title: "Play Track", action: #selector(contextPlay(_:)), keyEquivalent: "")
            playItem.target = self
            playItem.tag = row
            playItem.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
            menu.addItem(playItem)

            if isNavidrome {
                let rateSubmenu = NSMenu()
                rateSubmenu.autoenablesItems = false
                for star in 1...5 {
                    let title = "\(star) Star\(star == 1 ? "" : "s")"
                    let starItem = NSMenuItem(title: title, action: #selector(contextRate(_:)), keyEquivalent: "")
                    starItem.target = self
                    starItem.tag = row
                    starItem.representedObject = star
                    starItem.image = star <= track.userRating ? TrackTableAssets.starFilledImage : TrackTableAssets.starEmptyImage
                    rateSubmenu.addItem(starItem)
                }
                if track.userRating > 0 {
                    rateSubmenu.addItem(.separator())
                    let clearItem = NSMenuItem(title: "Clear Rating", action: #selector(contextRate(_:)), keyEquivalent: "")
                    clearItem.target = self
                    clearItem.tag = row
                    clearItem.representedObject = 0
                    rateSubmenu.addItem(clearItem)
                }
                let rateRoot = NSMenuItem(title: "Rate Song", action: nil, keyEquivalent: "")
                rateRoot.submenu = rateSubmenu
                menu.addItem(rateRoot)

                let downloadState = parent.offlineDownloads.state(forTrackID: track.id)
                switch downloadState {
                case .notDownloaded, .failed:
                    let dlItem = NSMenuItem(title: "Download for Offline", action: #selector(contextDownload(_:)), keyEquivalent: "")
                    dlItem.target = self
                    dlItem.tag = row
                    dlItem.isEnabled = parent.isConnected
                    dlItem.image = TrackTableAssets.downloadArrowImage
                    menu.addItem(dlItem)
                case .queued, .downloading:
                    let cancelItem = NSMenuItem(title: "Cancel Download", action: #selector(contextCancelDownload(_:)), keyEquivalent: "")
                    cancelItem.target = self
                    cancelItem.tag = row
                    cancelItem.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: nil)
                    menu.addItem(cancelItem)
                case .downloaded:
                    let removeItem = NSMenuItem(title: "Remove Download", action: #selector(contextRemoveDownload(_:)), keyEquivalent: "")
                    removeItem.target = self
                    removeItem.tag = row
                    removeItem.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
                    menu.addItem(removeItem)
                }
            }

            let playlistSubmenu = NSMenu()
            playlistSubmenu.autoenablesItems = false
            let newItem = NSMenuItem(title: "New Playlist…", action: #selector(contextNewPlaylist(_:)), keyEquivalent: "")
            newItem.target = self
            newItem.tag = row
            newItem.image = TrackTableAssets.plusImage
            playlistSubmenu.addItem(newItem)

            if !parent.playlistTargets.isEmpty {
                playlistSubmenu.addItem(.separator())
                let listIcon = NSImage(systemSymbolName: "music.note.list", accessibilityDescription: nil)
                for target in parent.playlistTargets {
                    let plItem = NSMenuItem(title: target.name, action: #selector(contextAddToPlaylist(_:)), keyEquivalent: "")
                    plItem.target = self
                    plItem.tag = row
                    plItem.representedObject = target.id
                    plItem.image = listIcon
                    playlistSubmenu.addItem(plItem)
                }
            }
            let playlistRoot = NSMenuItem(title: "Add to Playlist", action: nil, keyEquivalent: "")
            playlistRoot.submenu = playlistSubmenu
            menu.addItem(playlistRoot)
        }

        @objc private func contextPlay(_ sender: NSMenuItem) {
            didClickPlay(at: sender.tag)
        }

        @objc private func contextRate(_ sender: NSMenuItem) {
            let row = sender.tag
            guard row >= 0, row < tracks.count, let star = sender.representedObject as? Int else { return }
            let targetRating = (star == 0 || tracks[row].userRating == star) ? 0 : star
            didRate(at: row, rating: targetRating)
        }

        @objc private func contextDownload(_ sender: NSMenuItem) {
            didTriggerDownload(at: sender.tag)
        }

        @objc private func contextCancelDownload(_ sender: NSMenuItem) {
            didCancelDownload(at: sender.tag)
        }

        @objc private func contextRemoveDownload(_ sender: NSMenuItem) {
            didRemoveDownload(at: sender.tag)
        }

        @objc private func contextNewPlaylist(_ sender: NSMenuItem) {
            didRequestNewPlaylist(at: sender.tag)
        }

        @objc private func contextAddToPlaylist(_ sender: NSMenuItem) {
            guard let playlistID = sender.representedObject as? UUID else { return }
            didAddToPlaylist(at: sender.tag, playlistID: playlistID)
        }
    }
}

private final class TrackNSTableView: NSTableView {
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        true
    }
}

private final class TrackTableRowView: NSTableRowView {
    override var isOpaque: Bool { false }
    override var isEmphasized: Bool {
        get { false }
        set {}
    }
    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawBackground(in dirtyRect: NSRect) {}
}

private final class NonInteractiveTextField: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class NonInteractiveView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class TrackTableCellView: NSTableCellView {
    private var rowIndex: Int = 0
    private weak var actionDelegate: TrackCellActionDelegate?
    private var trackingClick: Bool = false

    private var lastTrack: DigitalTrack?
    private var lastRowIndex: Int?
    private var lastIsActive: Bool?
    private var lastRankNumber: Int?
    private var lastDownloadState: TrackDownloadState?
    private var lastIsConnected: Bool?
    private var lastUseLCDStyle: Bool?
    private var lastArtworkVersion: Int = -1
    private var currentArtworkKey: String?
    private var artworkLoadTask: Task<Void, Never>?

    private let trackNumberLabel = NonInteractiveTextField(labelWithString: "")
    private var trackNumberWidthConstraint: NSLayoutConstraint!
    private let artworkContainer = NonInteractiveView()
    private let artworkFillView = NonInteractiveView()
    private let artworkPlaceholderView = NSImageView()
    private let titleLabel = NonInteractiveTextField(labelWithString: "")
    private let subtitleLabel = NonInteractiveTextField(labelWithString: "")
    private let playCountSlot = NonInteractiveView()
    private let playCountContainer = NSView()
    private let playCountLabel = NSTextField(labelWithString: "")
    private let sourceBadgeSlot = NonInteractiveView()
    private let sourceBadgeContainer = NonInteractiveView()
    private let sourceBadgeLabel = NonInteractiveTextField(labelWithString: "")
    private let starRatingControl = TrackStarRatingControl()
    private let downloadControl = TrackDownloadNSControl()
    private let durationLabel = NonInteractiveTextField(labelWithString: "")
    private let playlistButton = TrackPlaylistNSButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        artworkLoadTask?.cancel()
        artworkLoadTask = nil
        currentArtworkKey = nil
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.backgroundColor = TrackTableAssets.inactiveBackgroundCG

        trackNumberLabel.alignment = .right
        trackNumberLabel.font = TrackTableAssets.trackNumFont
        trackNumberLabel.textColor = .secondaryLabelColor
        trackNumberLabel.lineBreakMode = .byClipping
        trackNumberLabel.translatesAutoresizingMaskIntoConstraints = false
        trackNumberLabel.setContentHuggingPriority(.required, for: .horizontal)
        trackNumberLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        trackNumberWidthConstraint = trackNumberLabel.widthAnchor.constraint(equalToConstant: 30)
        trackNumberWidthConstraint.isActive = true

        artworkContainer.wantsLayer = true
        artworkContainer.layer?.cornerRadius = 4
        artworkContainer.layer?.masksToBounds = true
        artworkContainer.layer?.borderWidth = 0.75
        artworkContainer.layer?.borderColor = TrackTableAssets.lcdTextNS.withAlphaComponent(0.22).cgColor
        artworkContainer.layer?.backgroundColor = TrackTableAssets.lcdTextNS.withAlphaComponent(0.08).cgColor
        artworkContainer.translatesAutoresizingMaskIntoConstraints = false
        artworkContainer.setContentHuggingPriority(.required, for: .horizontal)
        artworkContainer.setContentCompressionResistancePriority(.required, for: .horizontal)

        artworkPlaceholderView.imageScaling = .scaleProportionallyDown
        artworkPlaceholderView.translatesAutoresizingMaskIntoConstraints = false
        artworkContainer.addSubview(artworkPlaceholderView)

        artworkFillView.wantsLayer = true
        artworkFillView.layer?.contentsGravity = .resizeAspectFill
        artworkFillView.layer?.masksToBounds = true
        artworkFillView.translatesAutoresizingMaskIntoConstraints = false
        artworkContainer.addSubview(artworkFillView)

        NSLayoutConstraint.activate([
            artworkContainer.widthAnchor.constraint(equalToConstant: 38),
            artworkContainer.heightAnchor.constraint(equalToConstant: 38),
            artworkPlaceholderView.centerXAnchor.constraint(equalTo: artworkContainer.centerXAnchor),
            artworkPlaceholderView.centerYAnchor.constraint(equalTo: artworkContainer.centerYAnchor),
            artworkPlaceholderView.widthAnchor.constraint(equalToConstant: 18),
            artworkPlaceholderView.heightAnchor.constraint(equalToConstant: 18),
            artworkFillView.leadingAnchor.constraint(equalTo: artworkContainer.leadingAnchor),
            artworkFillView.trailingAnchor.constraint(equalTo: artworkContainer.trailingAnchor),
            artworkFillView.topAnchor.constraint(equalTo: artworkContainer.topAnchor),
            artworkFillView.bottomAnchor.constraint(equalTo: artworkContainer.bottomAnchor)
        ])

        titleLabel.font = TrackTableAssets.titleFont
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = TrackTableAssets.subtitleFont
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let textStack = NSStackView(views: [titleLabel, subtitleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)

        playCountSlot.translatesAutoresizingMaskIntoConstraints = false
        playCountSlot.setContentHuggingPriority(.required, for: .horizontal)
        playCountSlot.setContentCompressionResistancePriority(.required, for: .horizontal)

        playCountContainer.wantsLayer = true
        playCountContainer.layer?.cornerRadius = 3
        playCountContainer.layer?.backgroundColor = TrackTableAssets.playPillInactiveCG
        playCountContainer.translatesAutoresizingMaskIntoConstraints = false

        playCountLabel.font = TrackTableAssets.playCountFont
        playCountLabel.textColor = .secondaryLabelColor
        playCountLabel.translatesAutoresizingMaskIntoConstraints = false
        playCountContainer.addSubview(playCountLabel)
        playCountSlot.addSubview(playCountContainer)
        NSLayoutConstraint.activate([
            playCountSlot.widthAnchor.constraint(equalToConstant: 54),
            playCountSlot.heightAnchor.constraint(equalToConstant: 22),
            playCountContainer.trailingAnchor.constraint(equalTo: playCountSlot.trailingAnchor),
            playCountContainer.centerYAnchor.constraint(equalTo: playCountSlot.centerYAnchor),
            playCountContainer.leadingAnchor.constraint(greaterThanOrEqualTo: playCountSlot.leadingAnchor),
            playCountLabel.leadingAnchor.constraint(equalTo: playCountContainer.leadingAnchor, constant: 6),
            playCountLabel.trailingAnchor.constraint(equalTo: playCountContainer.trailingAnchor, constant: -6),
            playCountLabel.topAnchor.constraint(equalTo: playCountContainer.topAnchor, constant: 2),
            playCountLabel.bottomAnchor.constraint(equalTo: playCountContainer.bottomAnchor, constant: -2)
        ])

        sourceBadgeSlot.translatesAutoresizingMaskIntoConstraints = false
        sourceBadgeSlot.setContentHuggingPriority(.required, for: .horizontal)
        sourceBadgeSlot.setContentCompressionResistancePriority(.required, for: .horizontal)

        sourceBadgeContainer.wantsLayer = true
        sourceBadgeContainer.layer?.cornerRadius = 3
        sourceBadgeContainer.layer?.backgroundColor = TrackTableAssets.lcdPlayPillInactiveCG
        sourceBadgeContainer.translatesAutoresizingMaskIntoConstraints = false

        sourceBadgeLabel.font = TrackTableAssets.sourceBadgeFont
        sourceBadgeLabel.alignment = .center
        sourceBadgeLabel.textColor = TrackTableAssets.lcdTextDimNS
        sourceBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        sourceBadgeContainer.addSubview(sourceBadgeLabel)
        sourceBadgeSlot.addSubview(sourceBadgeContainer)
        NSLayoutConstraint.activate([
            sourceBadgeSlot.widthAnchor.constraint(equalToConstant: 56),
            sourceBadgeSlot.heightAnchor.constraint(equalToConstant: 22),
            sourceBadgeContainer.centerXAnchor.constraint(equalTo: sourceBadgeSlot.centerXAnchor),
            sourceBadgeContainer.centerYAnchor.constraint(equalTo: sourceBadgeSlot.centerYAnchor),
            sourceBadgeLabel.leadingAnchor.constraint(equalTo: sourceBadgeContainer.leadingAnchor, constant: 6),
            sourceBadgeLabel.trailingAnchor.constraint(equalTo: sourceBadgeContainer.trailingAnchor, constant: -6),
            sourceBadgeLabel.topAnchor.constraint(equalTo: sourceBadgeContainer.topAnchor, constant: 2.5),
            sourceBadgeLabel.bottomAnchor.constraint(equalTo: sourceBadgeContainer.bottomAnchor, constant: -2.5)
        ])

        starRatingControl.translatesAutoresizingMaskIntoConstraints = false
        starRatingControl.setContentHuggingPriority(.required, for: .horizontal)
        starRatingControl.setContentCompressionResistancePriority(.required, for: .horizontal)

        downloadControl.translatesAutoresizingMaskIntoConstraints = false
        downloadControl.setContentHuggingPriority(.required, for: .horizontal)
        downloadControl.setContentCompressionResistancePriority(.required, for: .horizontal)

        durationLabel.font = TrackTableAssets.durationFont
        durationLabel.textColor = .secondaryLabelColor
        durationLabel.alignment = .right
        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        durationLabel.setContentHuggingPriority(.required, for: .horizontal)
        durationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        playlistButton.translatesAutoresizingMaskIntoConstraints = false
        playlistButton.setContentHuggingPriority(.required, for: .horizontal)
        playlistButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let rootStack = NSStackView(views: [
            trackNumberLabel,
            artworkContainer,
            textStack,
            playCountSlot,
            sourceBadgeSlot,
            starRatingControl,
            downloadControl,
            durationLabel,
            playlistButton
        ])
        rootStack.orientation = .horizontal
        rootStack.alignment = .centerY
        rootStack.spacing = 6
        rootStack.detachesHiddenViews = false
        rootStack.setCustomSpacing(10, after: trackNumberLabel)
        rootStack.setCustomSpacing(10, after: artworkContainer)
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            rootStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            starRatingControl.widthAnchor.constraint(equalToConstant: 70),
            starRatingControl.heightAnchor.constraint(equalToConstant: 18),
            downloadControl.widthAnchor.constraint(equalToConstant: 24),
            downloadControl.heightAnchor.constraint(equalToConstant: 24),
            durationLabel.widthAnchor.constraint(equalToConstant: 48),
            playlistButton.widthAnchor.constraint(equalToConstant: 24),
            playlistButton.heightAnchor.constraint(equalToConstant: 24)
        ])

        starRatingControl.onRate = { [weak self] newRating in
            guard let self else { return }
            self.actionDelegate?.didRate(at: self.rowIndex, rating: newRating)
        }
        downloadControl.onDownload = { [weak self] in
            guard let self else { return }
            self.actionDelegate?.didTriggerDownload(at: self.rowIndex)
        }
        downloadControl.onCancel = { [weak self] in
            guard let self else { return }
            self.actionDelegate?.didCancelDownload(at: self.rowIndex)
        }
        downloadControl.onRemove = { [weak self] in
            guard let self else { return }
            self.actionDelegate?.didRemoveDownload(at: self.rowIndex)
        }
        playlistButton.menuProvider = { [weak self] in
            guard let self, let delegate = self.actionDelegate else { return nil }
            let menu = NSMenu()
            menu.autoenablesItems = false
            let newItem = NSMenuItem(title: "New Playlist…", action: #selector(self.handleNewPlaylist(_:)), keyEquivalent: "")
            newItem.target = self
            newItem.image = TrackTableAssets.plusImage
            menu.addItem(newItem)
            let targets = delegate.playlistTargetsForMenu()
            if !targets.isEmpty {
                menu.addItem(.separator())
                let listIcon = NSImage(systemSymbolName: "music.note.list", accessibilityDescription: nil)
                for target in targets {
                    let item = NSMenuItem(title: target.name, action: #selector(self.handleAddToPlaylist(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = target.id
                    item.image = listIcon
                    menu.addItem(item)
                }
            }
            return menu
        }
    }

    @objc private func handleNewPlaylist(_ sender: NSMenuItem) {
        actionDelegate?.didRequestNewPlaylist(at: rowIndex)
    }

    @objc private func handleAddToPlaylist(_ sender: NSMenuItem) {
        guard let playlistID = sender.representedObject as? UUID else { return }
        actionDelegate?.didAddToPlaylist(at: rowIndex, playlistID: playlistID)
    }

    func configure(
        track: DigitalTrack,
        rowIndex: Int,
        rankNumber: Int?,
        isActive: Bool,
        isNavidrome: Bool,
        downloadState: TrackDownloadState,
        isConnected: Bool,
        useLCDStyle: Bool,
        artworkVersion: Int,
        navidrome: NavidromeServerManager,
        localLibrary: LocalMusicLibraryManager,
        actionDelegate: TrackCellActionDelegate
    ) {
        self.rowIndex = rowIndex
        self.actionDelegate = actionDelegate

        if lastTrack == track,
           lastRowIndex == rowIndex,
           lastIsActive == isActive,
           lastRankNumber == rankNumber,
           lastDownloadState == downloadState,
           lastIsConnected == isConnected,
           lastUseLCDStyle == useLCDStyle,
           lastArtworkVersion == artworkVersion {
            return
        }

        let trackChanged = (lastTrack != track)
        let rowChanged = (lastRowIndex != rowIndex)
        let activeChanged = (lastIsActive != isActive)
        let rankChanged = (lastRankNumber != rankNumber)
        let styleChanged = (lastUseLCDStyle != useLCDStyle)
        let artworkVersionChanged = (lastArtworkVersion != artworkVersion)

        lastTrack = track
        lastRowIndex = rowIndex
        lastIsActive = isActive
        lastRankNumber = rankNumber
        lastDownloadState = downloadState
        lastIsConnected = isConnected
        lastUseLCDStyle = useLCDStyle
        lastArtworkVersion = artworkVersion

        if activeChanged || styleChanged {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if useLCDStyle {
                layer?.cornerRadius = 4
                layer?.backgroundColor = isActive ? TrackTableAssets.lcdActiveBackgroundCG : TrackTableAssets.lcdInactiveBackgroundCG
                layer?.borderWidth = isActive ? 0.9 : 0.5
                layer?.borderColor = isActive ? TrackTableAssets.lcdActiveBorderCG : TrackTableAssets.lcdInactiveBorderCG
                playCountContainer.layer?.cornerRadius = 3
                playCountContainer.layer?.backgroundColor = isActive ? TrackTableAssets.lcdPlayPillActiveCG : TrackTableAssets.lcdPlayPillInactiveCG
                sourceBadgeContainer.layer?.backgroundColor = TrackTableAssets.lcdPlayPillInactiveCG
                artworkContainer.layer?.borderColor = TrackTableAssets.lcdTextNS.withAlphaComponent(0.22).cgColor
                artworkContainer.layer?.backgroundColor = TrackTableAssets.lcdTextNS.withAlphaComponent(0.08).cgColor
            } else {
                layer?.cornerRadius = 5
                layer?.backgroundColor = isActive ? TrackTableAssets.activeBackgroundCG : TrackTableAssets.inactiveBackgroundCG
                layer?.borderWidth = isActive ? 0.75 : 0
                layer?.borderColor = isActive ? TrackTableAssets.activeBorderCG : nil
                playCountContainer.layer?.cornerRadius = 8
                playCountContainer.layer?.backgroundColor = isActive ? TrackTableAssets.playPillActiveCG : TrackTableAssets.playPillInactiveCG
                sourceBadgeContainer.layer?.backgroundColor = TrackTableAssets.playPillInactiveCG
                artworkContainer.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
                artworkContainer.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.25).cgColor
            }
            CATransaction.commit()

            titleLabel.font = isActive ? TrackTableAssets.titleBoldFont : TrackTableAssets.titleFont
            if useLCDStyle {
                titleLabel.textColor = isActive ? TrackTableAssets.lcdTextNS : TrackTableAssets.lcdText85NS
                subtitleLabel.textColor = isActive ? TrackTableAssets.lcdText75NS : TrackTableAssets.lcdTextDimNS
                durationLabel.textColor = isActive ? TrackTableAssets.lcdTextNS : TrackTableAssets.lcdTextDimNS
                playCountLabel.textColor = isActive ? TrackTableAssets.lcdTextNS : TrackTableAssets.lcdTextDimNS
                sourceBadgeLabel.textColor = TrackTableAssets.lcdTextDimNS
                artworkPlaceholderView.contentTintColor = TrackTableAssets.lcdTextDimNS
            } else {
                titleLabel.textColor = isActive ? .white : .labelColor
                subtitleLabel.textColor = isActive ? TrackTableAssets.white78 : .secondaryLabelColor
                durationLabel.textColor = isActive ? TrackTableAssets.white90 : .secondaryLabelColor
                playCountLabel.textColor = isActive ? TrackTableAssets.white92 : .secondaryLabelColor
                sourceBadgeLabel.textColor = .secondaryLabelColor
                artworkPlaceholderView.contentTintColor = .secondaryLabelColor
            }
            playlistButton.useLCDStyle = useLCDStyle
        }

        if rankChanged || activeChanged || styleChanged {
            trackNumberLabel.font = (rankNumber != nil) ? TrackTableAssets.trackNumBoldFont : TrackTableAssets.trackNumFont
            if useLCDStyle {
                trackNumberLabel.textColor = isActive ? TrackTableAssets.lcdTextNS : TrackTableAssets.lcdTextDimNS
            } else {
                trackNumberLabel.textColor = isActive ? .white : .secondaryLabelColor
            }
            let targetWidth: CGFloat = (rankNumber != nil) ? 34 : 30
            if trackNumberWidthConstraint.constant != targetWidth {
                trackNumberWidthConstraint.constant = targetWidth
            }
        }

        if trackChanged || rankChanged || rowChanged {
            if let rankNumber {
                trackNumberLabel.stringValue = "#\(rankNumber)"
            } else {
                trackNumberLabel.stringValue = "\(rowIndex + 1)"
            }
        }

        if trackChanged {
            titleLabel.stringValue = track.title
            subtitleLabel.stringValue = track.album.isEmpty ? track.artist : "\(track.artist) · \(track.album)"
            durationLabel.stringValue = track.formattedDuration

            let hidePlayCount = (track.playCount <= 0)
            if playCountContainer.isHidden != hidePlayCount {
                playCountContainer.isHidden = hidePlayCount
            }
            if !hidePlayCount {
                playCountLabel.stringValue = "▶ \(track.playCount)"
                if let lastPlayed = track.lastPlayed {
                    let relative = DigitalRowFormatters.relativeDateFormatter.localizedString(for: lastPlayed, relativeTo: Date())
                    playCountContainer.toolTip = "Played \(track.playCount) time(s) · Last: \(relative)"
                } else {
                    playCountContainer.toolTip = "Played \(track.playCount) time(s)"
                }
            } else {
                playCountContainer.toolTip = nil
            }
        }

        let sourceText: String = {
            if track.source == .local { return "LOCAL" }
            if case .downloaded = downloadState { return "OFFLINE" }
            return "SERVER"
        }()
        if sourceBadgeLabel.stringValue != sourceText {
            sourceBadgeLabel.stringValue = sourceText
        }

        if trackChanged || artworkVersionChanged {
            configureArtwork(for: track, navidrome: navidrome, localLibrary: localLibrary)
        }

        let hideNavidromeControls = !isNavidrome
        if starRatingControl.isHidden != hideNavidromeControls {
            starRatingControl.isHidden = hideNavidromeControls
        }
        if downloadControl.isHidden != hideNavidromeControls {
            downloadControl.isHidden = hideNavidromeControls
        }

        if isNavidrome {
            starRatingControl.useLCDStyle = useLCDStyle
            starRatingControl.rating = track.userRating
            downloadControl.configure(state: downloadState, isConnected: isConnected, useLCDStyle: useLCDStyle)
        }
    }

    private func configureArtwork(
        for track: DigitalTrack,
        navidrome: NavidromeServerManager,
        localLibrary: LocalMusicLibraryManager
    ) {
        let key: String = {
            switch track.source {
            case .local:
                return "local|\(track.albumID)|\(track.localArtworkURL?.path ?? "")|128"
            case .navidrome:
                return navidrome.thumbnailCacheKey(albumID: track.albumID, coverArtID: track.coverArtID)
            }
        }()

        let directImage: NSImage? = {
            switch track.source {
            case .local:
                return localLibrary.customFrontCovers[track.albumID]
                    ?? ThumbnailImageCache.shared.image(for: key)
            case .navidrome:
                return navidrome.albumFrontCovers[track.albumID]
                    ?? ThumbnailImageCache.shared.image(for: key)
            }
        }()

        if let directImage {
            artworkLoadTask?.cancel()
            artworkLoadTask = nil
            currentArtworkKey = key
            artworkFillView.isHidden = false
            artworkFillView.layer?.contents = directImage
            artworkPlaceholderView.isHidden = true
            return
        }

        if currentArtworkKey == key && artworkLoadTask != nil {
            return
        }

        artworkLoadTask?.cancel()
        currentArtworkKey = key
        artworkFillView.layer?.contents = nil
        artworkFillView.isHidden = true
        artworkPlaceholderView.isHidden = false
        artworkPlaceholderView.image = (track.source == .local)
            ? TrackTableAssets.artworkPlaceholderDiscImage
            : TrackTableAssets.artworkPlaceholderTrackImage

        let localAlbum = (track.source == .local) ? localLibrary.album(withID: track.albumID) : nil
        let localURL = track.localArtworkURL
        let albumID = track.albumID
        let coverArtID = track.coverArtID

        artworkLoadTask = Task { @MainActor [weak self] in
            let loaded: NSImage?
            switch track.source {
            case .local:
                let cg = await Task.detached(priority: .utility) { () -> CGImage? in
                    if let localAlbum,
                       let archived = MetadataArchiveStore.shared.loadDigitalAlbumFrontCover(for: localAlbum, maxPixelSize: 128) {
                        return archived
                    }
                    guard !Task.isCancelled else { return nil }
                    return localURL.flatMap { MetadataArchiveStore.loadThumbnail(from: $0, maxPixelSize: 128) }
                }.value
                if let cg {
                    let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    ThumbnailImageCache.shared.store(img, for: key)
                    loaded = img
                } else {
                    loaded = nil
                }
            case .navidrome:
                loaded = await navidrome.thumbnailImage(albumID: albumID, coverArtID: coverArtID)
            }

            guard let self, !Task.isCancelled, self.currentArtworkKey == key else { return }
            self.artworkLoadTask = nil
            if let loaded {
                self.artworkFillView.isHidden = false
                self.artworkFillView.layer?.contents = loaded
                self.artworkPlaceholderView.isHidden = true
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        trackingClick = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { trackingClick = false }
        guard trackingClick else { return }
        let location = convert(event.locationInWindow, from: nil)
        if bounds.contains(location) {
            actionDelegate?.didClickPlay(at: rowIndex)
        }
    }
}

private final class TrackStarRatingControl: NSView {
    var useLCDStyle: Bool = false {
        didSet {
            if useLCDStyle != oldValue {
                updateStarAppearances()
            }
        }
    }
    var rating: Int = 0 {
        didSet {
            if rating != oldValue {
                updateStarAppearances()
                updateTooltip()
            }
        }
    }
    var onRate: ((Int) -> Void)?

    private var hoverStar: Int?
    private var starViews: [NSImageView] = []
    private var trackingAreaRef: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for idx in 0..<5 {
            let iv = NSImageView()
            iv.imageScaling = .scaleProportionallyDown
            iv.frame = NSRect(x: 1.5 + CGFloat(idx) * 13.5, y: 1, width: 12, height: 16)
            addSubview(iv)
            starViews.append(iv)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
        updateStarAppearances()
        updateTooltip()
    }

    required init?(coder: NSCoder) { nil }

    private func starIndex(for event: NSEvent) -> Int {
        let loc = convert(event.locationInWindow, from: nil)
        let raw = Int(floor((loc.x - 1.5) / 13.5)) + 1
        return max(1, min(5, raw))
    }

    private func updateStarAppearances() {
        let displayRating = hoverStar ?? rating
        let filledColor = useLCDStyle ? TrackTableAssets.lcdTextNS : TrackTableAssets.starFilledColor
        let emptyColor = useLCDStyle ? TrackTableAssets.lcdTextDim55NS : TrackTableAssets.starEmptyColor
        for (idx, iv) in starViews.enumerated() {
            let filled = (idx + 1) <= displayRating
            let targetImage = filled ? TrackTableAssets.starFilledImage : TrackTableAssets.starEmptyImage
            if iv.image !== targetImage {
                iv.image = targetImage
            }
            iv.contentTintColor = filled ? filledColor : emptyColor
        }
    }

    private func updateTooltip() {
        toolTip = rating > 0 ? "Rated \(rating)/5 (click active star to clear)" : "Rate 1–5 stars"
    }

    override func mouseMoved(with event: NSEvent) {
        let next = starIndex(for: event)
        if hoverStar != next {
            hoverStar = next
            updateStarAppearances()
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoverStar != nil {
            hoverStar = nil
            updateStarAppearances()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let star = starIndex(for: event)
        onRate?(rating == star ? 0 : star)
    }
}

private final class TrackDownloadNSControl: NSView {
    var onDownload: (() -> Void)?
    var onCancel: (() -> Void)?
    var onRemove: (() -> Void)?

    private var currentState: TrackDownloadState = .notDownloaded
    private var isConnected: Bool = false
    private var useLCDStyle: Bool = false
    private var hasConfigured = false

    private let iconView = NSImageView()
    private let ringTrackLayer = CAShapeLayer()
    private let ringProgressLayer = CAShapeLayer()
    private let stopSquareLayer = CALayer()

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        iconView.imageScaling = .scaleProportionallyDown
        iconView.frame = NSRect(x: 4, y: 4, width: 16, height: 16)
        addSubview(iconView)

        let ringRect = CGRect(x: 4.5, y: 4.5, width: 15, height: 15)
        let center = CGPoint(x: ringRect.midX, y: ringRect.midY)
        let circlePath = CGMutablePath()
        circlePath.addArc(center: center, radius: 7.5, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: false)

        ringTrackLayer.path = circlePath
        ringTrackLayer.fillColor = nil
        ringTrackLayer.strokeColor = TrackTableAssets.ringTrackDarkCG
        ringTrackLayer.lineWidth = 2
        ringTrackLayer.isHidden = true
        layer?.addSublayer(ringTrackLayer)

        ringProgressLayer.path = circlePath
        ringProgressLayer.fillColor = nil
        ringProgressLayer.strokeColor = TrackTableAssets.ringProgressDarkCG
        ringProgressLayer.lineWidth = 2
        ringProgressLayer.lineCap = .round
        ringProgressLayer.strokeEnd = 0
        ringProgressLayer.isHidden = true
        layer?.addSublayer(ringProgressLayer)

        stopSquareLayer.frame = CGRect(x: 9, y: 9, width: 6, height: 6)
        stopSquareLayer.cornerRadius = 1
        stopSquareLayer.backgroundColor = TrackTableAssets.stopSquareDarkCG
        stopSquareLayer.isHidden = true
        layer?.addSublayer(stopSquareLayer)
    }

    required init?(coder: NSCoder) { nil }

    func configure(state: TrackDownloadState, isConnected: Bool, useLCDStyle: Bool) {
        if hasConfigured, currentState == state, self.isConnected == isConnected, self.useLCDStyle == useLCDStyle {
            return
        }
        hasConfigured = true
        let styleChanged = (self.useLCDStyle != useLCDStyle)
        self.currentState = state
        self.isConnected = isConnected
        self.useLCDStyle = useLCDStyle

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if styleChanged {
            ringTrackLayer.strokeColor = useLCDStyle ? TrackTableAssets.lcdRingTrackCG : TrackTableAssets.ringTrackDarkCG
            ringProgressLayer.strokeColor = useLCDStyle ? TrackTableAssets.lcdRingProgressCG : TrackTableAssets.ringProgressDarkCG
            stopSquareLayer.backgroundColor = useLCDStyle ? TrackTableAssets.lcdStopSquareCG : TrackTableAssets.stopSquareDarkCG
        }

        switch state {
        case .notDownloaded:
            iconView.isHidden = false
            iconView.image = TrackTableAssets.downloadArrowImage
            if useLCDStyle {
                iconView.contentTintColor = isConnected ? TrackTableAssets.lcdText75NS : TrackTableAssets.lcdTextDim45NS
            } else {
                iconView.contentTintColor = isConnected ? TrackTableAssets.downloadIdleConnected : TrackTableAssets.downloadIdleDisconnected
            }
            ringTrackLayer.isHidden = true
            ringProgressLayer.isHidden = true
            stopSquareLayer.isHidden = true
            toolTip = isConnected ? "Download song for offline playback" : "Connect to Navidrome to download"

        case .failed(let message):
            iconView.isHidden = false
            iconView.image = TrackTableAssets.downloadFailedImage
            iconView.contentTintColor = useLCDStyle ? TrackTableAssets.lcdDownloadFailedNS : .systemOrange
            ringTrackLayer.isHidden = true
            ringProgressLayer.isHidden = true
            stopSquareLayer.isHidden = true
            toolTip = "Download failed: \(message). Click to retry."

        case .queued:
            iconView.isHidden = false
            iconView.image = TrackTableAssets.queuedXImage
            iconView.contentTintColor = useLCDStyle ? TrackTableAssets.lcdText85NS : TrackTableAssets.downloadQueuedX
            ringTrackLayer.isHidden = false
            ringProgressLayer.isHidden = true
            stopSquareLayer.isHidden = true
            toolTip = "Queued for download (click to cancel)"

        case .downloading(let progress):
            iconView.isHidden = true
            ringTrackLayer.isHidden = false
            ringProgressLayer.isHidden = false
            ringProgressLayer.strokeEnd = CGFloat(max(0.05, min(1.0, progress)))
            stopSquareLayer.isHidden = false
            toolTip = "Downloading \(Int((progress * 100).rounded()))% — click to cancel"

        case .downloaded(let fileSizeBytes):
            iconView.isHidden = false
            iconView.image = TrackTableAssets.downloadedImage
            iconView.contentTintColor = useLCDStyle ? TrackTableAssets.lcdDownloadGreenNS : TrackTableAssets.downloadGreen
            ringTrackLayer.isHidden = true
            ringProgressLayer.isHidden = true
            stopSquareLayer.isHidden = true
            toolTip = "Downloaded offline (\(ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file))). Click to remove."
        }
    }

    override func mouseDown(with event: NSEvent) {
        switch currentState {
        case .notDownloaded, .failed:
            if isConnected { onDownload?() }
        case .queued, .downloading:
            onCancel?()
        case .downloaded(let fileSizeBytes):
            let menu = NSMenu()
            menu.autoenablesItems = false
            let infoItem = NSMenuItem(
                title: "Downloaded · \(ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file))",
                action: nil,
                keyEquivalent: ""
            )
            infoItem.isEnabled = false
            menu.addItem(infoItem)
            menu.addItem(.separator())
            let removeItem = NSMenuItem(title: "Remove Download", action: #selector(handleRemove(_:)), keyEquivalent: "")
            removeItem.target = self
            removeItem.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
            menu.addItem(removeItem)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 2), in: self)
        }
    }

    @objc private func handleRemove(_ sender: NSMenuItem) {
        onRemove?()
    }
}

private final class TrackPlaylistNSButton: NSView {
    var menuProvider: (() -> NSMenu?)?
    var useLCDStyle: Bool = false {
        didSet {
            if useLCDStyle != oldValue {
                applyStyle()
            }
        }
    }

    private let iconView = NSImageView(frame: NSRect(x: 5, y: 5, width: 14, height: 14))

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 4

        iconView.imageScaling = .scaleProportionallyDown
        iconView.image = TrackTableAssets.plusImage
        addSubview(iconView)
        applyStyle()
        toolTip = "Add track to playlist"
    }

    required init?(coder: NSCoder) { nil }

    private func applyStyle() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if useLCDStyle {
            layer?.cornerRadius = 3
            layer?.backgroundColor = TrackTableAssets.lcdPlusButtonBgCG
            layer?.borderWidth = 0.75
            layer?.borderColor = TrackTableAssets.lcdPlusButtonBorderCG
            iconView.contentTintColor = TrackTableAssets.lcdTextNS
        } else {
            layer?.cornerRadius = 4
            layer?.backgroundColor = TrackTableAssets.plusButtonBgCG
            layer?.borderWidth = 0
            layer?.borderColor = nil
            iconView.contentTintColor = TrackTableAssets.white62
        }
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        guard let menu = menuProvider?() else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 2), in: self)
    }
}

// MARK: - Virtualized Native Album Grid (Zero SwiftUI Resize Diffing)

@MainActor
private enum AlbumGridAssets {
    static let cardItemID = NSUserInterfaceItemIdentifier("VirtualAlbumGridCardItem")
    static let drawerItemID = NSUserInterfaceItemIdentifier("VirtualAlbumGridDrawerItem")

    static let titleFont = NSFont.systemFont(ofSize: 12.5, weight: .bold)
    static let subtitleFont = NSFont.systemFont(ofSize: 11, weight: .regular)
    static let statsFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)

    static let cardSelectedBgCG = TrackTableAssets.lcdTextNS.withAlphaComponent(0.14).cgColor
    static let cardNormalBgCG = TrackTableAssets.lcdTextNS.withAlphaComponent(0.05).cgColor
    static let cardSelectedBorderCG = TrackTableAssets.lcdTextNS.withAlphaComponent(0.50).cgColor
    static let cardNormalBorderCG = TrackTableAssets.lcdTextNS.withAlphaComponent(0.14).cgColor
    static let artSelectedBorderCG = TrackTableAssets.lcdTextNS.withAlphaComponent(0.65).cgColor
    static let artNormalBorderCG = TrackTableAssets.lcdTextNS.withAlphaComponent(0.24).cgColor
    static let artPlaceholderLocalBgCG = NSColor.black.withAlphaComponent(0.26).cgColor
    static let artPlaceholderRemoteBgCG = NSColor.black.withAlphaComponent(0.32).cgColor
    static let placeholderIconTint = NSColor.white.withAlphaComponent(0.35)

    static let artworkPlaceholderDiscImage: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 32, weight: .regular)
        let img = NSImage(systemSymbolName: "opticaldisc", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        return img
    }()

    static let artworkPlaceholderRemoteImage: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 30, weight: .regular)
        let img = NSImage(systemSymbolName: "music.note.list", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        return img
    }()

    static let badgeDownloadedImage: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white, NSColor(red: 0.08, green: 0.42, blue: 0.16, alpha: 1)]))
        return NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
    }()

    static let badgePartialImage: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        let img = NSImage(systemSymbolName: "arrow.down.circle.dotted", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        return img
    }()
}

private struct VirtualAlbumGridView: NSViewRepresentable {
    let albums: [DigitalAlbum]
    let selectedAlbum: DigitalAlbum?
    let isDrawerLoading: Bool
    let activePlayingTrackID: String?
    let isConnected: Bool
    let playlistTargets: [DigitalPlaylistMenuTarget]
    let offlineDownloads: OfflineDownloadManager
    let navidrome: NavidromeServerManager
    let localLibrary: LocalMusicLibraryManager
    let localCustomCovers: [String: NSImage]
    let navidromeFrontCovers: [String: NSImage]
    let enrichedAlbumIDs: Set<String>
    let coverRevisionByAlbumID: [String: Int]
    let albumStatsCount: Int
    var isChristmasTheme: Bool = false
    let pendingScrollAlbumID: String?
    let pendingScrollNonce: UUID?
    let onClearPendingScroll: () -> Void
    let onSelectAlbum: (DigitalAlbum) -> Void
    let onPlayAlbum: (DigitalAlbum) -> Void
    let onNewPlaylistForAlbum: (DigitalAlbum) -> Void
    let onAddAlbumToPlaylist: (DigitalAlbum, UUID) -> Void
    let onDownloadAlbum: (DigitalAlbum) -> Void
    let onCancelDownloadAlbum: (DigitalAlbum) -> Void
    let onRemoveDownloadAlbum: (DigitalAlbum) -> Void
    let onRateAlbum: (DigitalAlbum, Int) -> Void
    let drawerContent: (DigitalAlbum) -> AnyView

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.borderType = .noBorder
        scrollView.appearance = NSAppearance(named: .aqua)
        scrollView.contentView.drawsBackground = false

        let layout = AlbumGridCollectionLayout()
        let collectionView = AlbumGridCollectionView()
        collectionView.collectionViewLayout = layout
        collectionView.backgroundColors = [.clear]
        collectionView.isSelectable = false
        collectionView.allowsMultipleSelection = false
        collectionView.register(AlbumGridCardCollectionItem.self, forItemWithIdentifier: AlbumGridAssets.cardItemID)
        collectionView.register(AlbumGridDrawerCollectionItem.self, forItemWithIdentifier: AlbumGridAssets.drawerItemID)

        let coordinator = context.coordinator
        coordinator.collectionView = collectionView
        coordinator.scrollView = scrollView
        coordinator.layout = layout
        collectionView.dataSource = coordinator
        collectionView.delegate = coordinator
        collectionView.layoutCoordinator = coordinator

        let contextMenu = NSMenu()
        contextMenu.autoenablesItems = false
        contextMenu.delegate = coordinator
        collectionView.menu = contextMenu

        coordinator.syncFromParent(self, isInitial: true)

        scrollView.documentView = collectionView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.syncFromParent(self, isInitial: false)
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate, NSMenuDelegate {
        var parent: VirtualAlbumGridView
        weak var collectionView: AlbumGridCollectionView?
        weak var scrollView: NSScrollView?
        weak var layout: AlbumGridCollectionLayout?

        var albums: [DigitalAlbum] = []
        private var albumIndexByID: [String: Int] = [:]
        private var lastBufferAddress: UnsafePointer<DigitalAlbum>?
        private var lastAlbumsCount: Int = -1
        private var lastSelectedAlbum: DigitalAlbum?
        private var lastIsDrawerLoading: Bool = false
        private var lastActivePlayingTrackID: String?
        private var lastIsConnected: Bool = false
        private var lastPlaylistTargets: [DigitalPlaylistMenuTarget] = []
        private var lastLocalCustomCovers: [String: NSImage] = [:]
        private var lastNavidromeFrontCovers: [String: NSImage] = [:]
        private var lastEnrichedAlbumIDs: Set<String> = []
        private var lastCoverRevisionByAlbumID: [String: Int] = [:]
        private var lastAlbumStatsCount: Int = -1
        private var lastIsChristmasTheme: Bool = false
        private var lastDownloadFingerprint = VirtualTrackTableView.DownloadFingerprint(
            downloadedCount: -1,
            activeCount: -1,
            queuedCount: -1,
            errorCount: -1
        )
        private var lastHandledScrollNonce: UUID?
        private var isPendingDrawerHeightInvalidation = false

        init(parent: VirtualAlbumGridView) {
            self.parent = parent
        }

        func syncFromParent(_ newParent: VirtualAlbumGridView, isInitial: Bool) {
            self.parent = newParent

            let newAddress = newParent.albums.withUnsafeBufferPointer { $0.baseAddress }
            let newCount = newParent.albums.count
            let isSameBuffer = !isInitial
                && newCount == lastAlbumsCount
                && ((newAddress != nil && newAddress == lastBufferAddress) || (newCount == 0 && lastAlbumsCount == 0))
            let isSameSmallArray = !isInitial
                && !isSameBuffer
                && newCount == lastAlbumsCount
                && newCount <= 500
                && newParent.albums == albums
            let albumsChanged = isInitial || (!isSameBuffer && !isSameSmallArray)

            let oldSelectedID = lastSelectedAlbum?.id
            let newSelectedID = newParent.selectedAlbum?.id
            let selectedIDChanged = !isInitial && oldSelectedID != newSelectedID
            let selectedAlbumContentChanged = !isInitial && newParent.selectedAlbum != lastSelectedAlbum
            let drawerLoadingChanged = !isInitial && newParent.isDrawerLoading != lastIsDrawerLoading
            let activeTrackChanged = !isInitial && newParent.activePlayingTrackID != lastActivePlayingTrackID
            let connectedChanged = !isInitial && newParent.isConnected != lastIsConnected
            let playlistsChanged = !isInitial && newParent.playlistTargets != lastPlaylistTargets
            let localCoversChanged = !isInitial && newParent.localCustomCovers != lastLocalCustomCovers
            let remoteCoversChanged = !isInitial && newParent.navidromeFrontCovers != lastNavidromeFrontCovers
            let enrichedChanged = !isInitial && newParent.enrichedAlbumIDs != lastEnrichedAlbumIDs
            let coverRevChanged = !isInitial && newParent.coverRevisionByAlbumID != lastCoverRevisionByAlbumID
            let statsCountChanged = !isInitial && newParent.albumStatsCount != lastAlbumStatsCount
            let themeChanged = !isInitial && newParent.isChristmasTheme != lastIsChristmasTheme

            let fingerprint = VirtualTrackTableView.DownloadFingerprint(
                downloadedCount: newParent.offlineDownloads.recordsByTrackID.count,
                activeCount: newParent.offlineDownloads.activeTrackIDs.count,
                queuedCount: newParent.offlineDownloads.queuedTrackIDs.count,
                errorCount: newParent.offlineDownloads.errorsByTrackID.count
            )
            let downloadsChanged = isInitial
                || fingerprint != lastDownloadFingerprint
                || fingerprint.activeCount > 0

            lastSelectedAlbum = newParent.selectedAlbum
            lastIsDrawerLoading = newParent.isDrawerLoading
            lastActivePlayingTrackID = newParent.activePlayingTrackID
            lastIsConnected = newParent.isConnected
            lastPlaylistTargets = newParent.playlistTargets
            lastLocalCustomCovers = newParent.localCustomCovers
            lastNavidromeFrontCovers = newParent.navidromeFrontCovers
            lastEnrichedAlbumIDs = newParent.enrichedAlbumIDs
            lastCoverRevisionByAlbumID = newParent.coverRevisionByAlbumID
            lastAlbumStatsCount = newParent.albumStatsCount
            lastIsChristmasTheme = newParent.isChristmasTheme
            lastDownloadFingerprint = fingerprint

            if albumsChanged {
                albums = newParent.albums
                lastBufferAddress = newAddress
                lastAlbumsCount = newCount
                var indexMap: [String: Int] = Dictionary(minimumCapacity: newCount)
                for (idx, album) in albums.enumerated() {
                    indexMap[album.id] = idx
                }
                albumIndexByID = indexMap
            }

            let expandedIndex = newSelectedID.flatMap { albumIndexByID[$0] }
            if albumsChanged { layout?.albums = albums }
            layout?.expandedAlbumIndex = expandedIndex

            if albumsChanged || selectedIDChanged {
                collectionView?.reloadData()
                if selectedIDChanged, let expandedIndex {
                    scrollAlbumRowIntoViewIfNeeded(at: expandedIndex)
                }
            } else {
                if connectedChanged || downloadsChanged || localCoversChanged || remoteCoversChanged || enrichedChanged || coverRevChanged || themeChanged {
                    reconfigureVisibleCards()
                }
                if newParent.selectedAlbum != nil && (selectedAlbumContentChanged || drawerLoadingChanged || activeTrackChanged || connectedChanged || playlistsChanged || downloadsChanged || localCoversChanged || remoteCoversChanged || enrichedChanged || coverRevChanged || statsCountChanged || themeChanged) {
                    updateVisibleDrawer()
                }
            }

            if let nonce = newParent.pendingScrollNonce,
               nonce != lastHandledScrollNonce,
               let targetID = newParent.pendingScrollAlbumID,
               let targetIdx = albumIndexByID[targetID] {
                lastHandledScrollNonce = nonce
                DispatchQueue.main.async { [weak self] in
                    self?.scrollToAlbumAndDrawer(at: targetIdx)
                    newParent.onClearPendingScroll()
                }
            }
        }

        private func reconfigureVisibleCards() {
            guard let collectionView else { return }
            for item in collectionView.visibleItems() {
                guard let cardItem = item as? AlbumGridCardCollectionItem,
                      let indexPath = collectionView.indexPath(for: cardItem),
                      indexPath.section == 0,
                      indexPath.item < albums.count else { continue }
                configureCardItem(cardItem, at: indexPath.item)
            }
        }

        private func updateVisibleDrawer() {
            guard let collectionView, let expanded = parent.selectedAlbum else { return }
            for item in collectionView.visibleItems() {
                if let drawerItem = item as? AlbumGridDrawerCollectionItem {
                    drawerItem.configure(
                        rootView: parent.drawerContent(expanded),
                        onHeightChange: { [weak self] height in
                            self?.updateDrawerHeight(height)
                        }
                    )
                }
            }
        }

        func updateDrawerHeight(_ height: CGFloat) {
            guard let layout else { return }
            let clamped = max(120, ceil(height))
            guard abs(clamped - layout.drawerHeight) > 1.0 else { return }
            layout.drawerHeight = clamped
            guard !isPendingDrawerHeightInvalidation else { return }
            isPendingDrawerHeightInvalidation = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isPendingDrawerHeightInvalidation = false
                self.layout?.invalidateLayout()
            }
        }

        private func scrollAlbumRowIntoViewIfNeeded(at index: Int) {
            guard let collectionView, let layout else { return }
            layout.prepare()
            guard let cardFrame = layout.cardFrame(at: index) else { return }
            let visible = collectionView.visibleRect
            if cardFrame.minY >= visible.midY && visible.height > 0 {
                let targetY = max(0, cardFrame.minY - 24)
                collectionView.enclosingScrollView?.contentView.setBoundsOrigin(NSPoint(x: 0, y: targetY))
            }
        }

        private func scrollToAlbumAndDrawer(at index: Int) {
            guard let collectionView, let layout else { return }
            layout.prepare()
            guard let cardFrame = layout.cardFrame(at: index) else { return }
            let targetY = max(0, cardFrame.minY - 10)
            collectionView.enclosingScrollView?.contentView.setBoundsOrigin(NSPoint(x: 0, y: targetY))
        }

        private func configureCardItem(_ item: AlbumGridCardCollectionItem, at index: Int) {
            let album = albums[index]
            let isSelected = (parent.selectedAlbum?.id == album.id)
            let downloadState: AlbumDownloadState = {
                guard case .navidrome = album.source else { return .notDownloaded }
                return parent.offlineDownloads.state(forAlbumID: album.id, tracks: album.tracks)
            }()
            let customImage: NSImage? = {
                switch album.source {
                case .local: return parent.localCustomCovers[album.id]
                case .navidrome: return parent.navidromeFrontCovers[album.id]
                }
            }()
            let isEnriched = parent.enrichedAlbumIDs.contains(album.id)
            let coverRevision = parent.coverRevisionByAlbumID[album.id, default: 0]

            item.configure(
                album: album,
                isSelected: isSelected,
                downloadState: downloadState,
                customImage: customImage,
                isEnriched: isEnriched,
                coverRevision: coverRevision,
                isChristmasTheme: parent.isChristmasTheme,
                navidrome: parent.navidrome,
                localLibrary: parent.localLibrary,
                onSelect: { [weak self] selected in
                    self?.parent.onSelectAlbum(selected)
                }
            )
        }

        // MARK: NSCollectionViewDataSource

        func numberOfSections(in collectionView: NSCollectionView) -> Int {
            layout?.expandedAlbumIndex != nil ? 2 : 1
        }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
            section == 0 ? albums.count : (layout?.expandedAlbumIndex != nil ? 1 : 0)
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            itemForRepresentedObjectAt indexPath: IndexPath
        ) -> NSCollectionViewItem {
            if indexPath.section == 1 {
                let item = collectionView.makeItem(
                    withIdentifier: AlbumGridAssets.drawerItemID,
                    for: indexPath
                ) as! AlbumGridDrawerCollectionItem
                if let expanded = parent.selectedAlbum {
                    item.configure(
                        rootView: parent.drawerContent(expanded),
                        onHeightChange: { [weak self] height in
                            self?.updateDrawerHeight(height)
                        }
                    )
                }
                return item
            }

            let item = collectionView.makeItem(
                withIdentifier: AlbumGridAssets.cardItemID,
                for: indexPath
            ) as! AlbumGridCardCollectionItem
            if indexPath.item < albums.count {
                configureCardItem(item, at: indexPath.item)
            }
            return item
        }

        // MARK: NSMenuDelegate (Lazy Right-Click Context Menu)

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let collectionView, let window = collectionView.window else { return }
            let screenPoint = NSEvent.mouseLocation
            let windowPoint = window.convertPoint(fromScreen: screenPoint)
            let viewPoint = collectionView.convert(windowPoint, from: nil)
            guard let indexPath = collectionView.indexPathForItem(at: viewPoint),
                  indexPath.section == 0,
                  indexPath.item >= 0,
                  indexPath.item < albums.count else {
                return
            }

            let idx = indexPath.item
            let album = albums[idx]

            let playItem = NSMenuItem(title: "Play Album", action: #selector(contextPlayAlbum(_:)), keyEquivalent: "")
            playItem.target = self
            playItem.tag = idx
            playItem.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
            menu.addItem(playItem)

            let playlistSubmenu = NSMenu()
            playlistSubmenu.autoenablesItems = false
            let newItem = NSMenuItem(title: "New Playlist…", action: #selector(contextNewPlaylist(_:)), keyEquivalent: "")
            newItem.target = self
            newItem.tag = idx
            newItem.image = TrackTableAssets.plusImage
            playlistSubmenu.addItem(newItem)

            if !parent.playlistTargets.isEmpty {
                playlistSubmenu.addItem(.separator())
                let listIcon = NSImage(systemSymbolName: "music.note.list", accessibilityDescription: nil)
                for target in parent.playlistTargets {
                    let plItem = NSMenuItem(title: target.name, action: #selector(contextAddToPlaylist(_:)), keyEquivalent: "")
                    plItem.target = self
                    plItem.tag = idx
                    plItem.representedObject = target.id
                    plItem.image = listIcon
                    playlistSubmenu.addItem(plItem)
                }
            }
            let playlistRoot = NSMenuItem(title: "Add to Playlist", action: nil, keyEquivalent: "")
            playlistRoot.submenu = playlistSubmenu
            menu.addItem(playlistRoot)

            if case .navidrome = album.source {
                menu.addItem(.separator())
                let state = parent.offlineDownloads.state(forAlbumID: album.id, tracks: album.tracks)
                switch state {
                case .notDownloaded:
                    let dlItem = NSMenuItem(title: "Download Album", action: #selector(contextDownloadAlbum(_:)), keyEquivalent: "")
                    dlItem.target = self
                    dlItem.tag = idx
                    dlItem.isEnabled = parent.isConnected
                    dlItem.image = TrackTableAssets.downloadArrowImage
                    menu.addItem(dlItem)
                case .partiallyDownloaded:
                    let dlItem = NSMenuItem(title: "Download Remaining", action: #selector(contextDownloadAlbum(_:)), keyEquivalent: "")
                    dlItem.target = self
                    dlItem.tag = idx
                    dlItem.isEnabled = parent.isConnected
                    dlItem.image = TrackTableAssets.downloadArrowImage
                    menu.addItem(dlItem)
                    let rmItem = NSMenuItem(title: "Remove Downloads", action: #selector(contextRemoveDownload(_:)), keyEquivalent: "")
                    rmItem.target = self
                    rmItem.tag = idx
                    rmItem.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
                    menu.addItem(rmItem)
                case .downloading:
                    let cancelItem = NSMenuItem(title: "Cancel Download", action: #selector(contextCancelDownload(_:)), keyEquivalent: "")
                    cancelItem.target = self
                    cancelItem.tag = idx
                    cancelItem.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: nil)
                    menu.addItem(cancelItem)
                case .downloaded:
                    let rmItem = NSMenuItem(title: "Remove Download", action: #selector(contextRemoveDownload(_:)), keyEquivalent: "")
                    rmItem.target = self
                    rmItem.tag = idx
                    rmItem.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
                    menu.addItem(rmItem)
                }

                let rateSubmenu = NSMenu()
                rateSubmenu.autoenablesItems = false
                for star in 1...5 {
                    let starItem = NSMenuItem(
                        title: "\(star) Star\(star == 1 ? "" : "s")",
                        action: #selector(contextRateAlbum(_:)),
                        keyEquivalent: ""
                    )
                    starItem.target = self
                    starItem.tag = idx
                    starItem.representedObject = star
                    starItem.image = star <= album.userRating ? TrackTableAssets.starFilledImage : TrackTableAssets.starEmptyImage
                    rateSubmenu.addItem(starItem)
                }
                if album.userRating > 0 {
                    rateSubmenu.addItem(.separator())
                    let clearItem = NSMenuItem(title: "Clear Rating", action: #selector(contextRateAlbum(_:)), keyEquivalent: "")
                    clearItem.target = self
                    clearItem.tag = idx
                    clearItem.representedObject = 0
                    rateSubmenu.addItem(clearItem)
                }
                let rateRoot = NSMenuItem(title: "Rate Album", action: nil, keyEquivalent: "")
                rateRoot.submenu = rateSubmenu
                menu.addItem(rateRoot)
            }
        }

        @objc private func contextPlayAlbum(_ sender: NSMenuItem) {
            guard sender.tag >= 0, sender.tag < albums.count else { return }
            parent.onPlayAlbum(albums[sender.tag])
        }

        @objc private func contextNewPlaylist(_ sender: NSMenuItem) {
            guard sender.tag >= 0, sender.tag < albums.count else { return }
            parent.onNewPlaylistForAlbum(albums[sender.tag])
        }

        @objc private func contextAddToPlaylist(_ sender: NSMenuItem) {
            guard sender.tag >= 0, sender.tag < albums.count,
                  let playlistID = sender.representedObject as? UUID else { return }
            parent.onAddAlbumToPlaylist(albums[sender.tag], playlistID)
        }

        @objc private func contextDownloadAlbum(_ sender: NSMenuItem) {
            guard sender.tag >= 0, sender.tag < albums.count else { return }
            parent.onDownloadAlbum(albums[sender.tag])
        }

        @objc private func contextCancelDownload(_ sender: NSMenuItem) {
            guard sender.tag >= 0, sender.tag < albums.count else { return }
            parent.onCancelDownloadAlbum(albums[sender.tag])
        }

        @objc private func contextRemoveDownload(_ sender: NSMenuItem) {
            guard sender.tag >= 0, sender.tag < albums.count else { return }
            parent.onRemoveDownloadAlbum(albums[sender.tag])
        }

        @objc private func contextRateAlbum(_ sender: NSMenuItem) {
            guard sender.tag >= 0, sender.tag < albums.count,
                  let star = sender.representedObject as? Int else { return }
            parent.onRateAlbum(albums[sender.tag], star)
        }
    }
}

private final class AlbumGridCollectionView: NSCollectionView {
    weak var layoutCoordinator: VirtualAlbumGridView.Coordinator?

    override func setFrameSize(_ newSize: NSSize) {
        let oldWidth = frame.width
        let widthChanged = abs(newSize.width - oldWidth) > 0.25
        var anchorAlbumIndex: Int?

        if widthChanged, let layout = collectionViewLayout as? AlbumGridCollectionLayout {
            let oldCols = layout.columnsCount(forWidth: oldWidth)
            let newCols = layout.columnsCount(forWidth: newSize.width)
            if oldCols != newCols, oldCols > 0 {
                let topY = visibleRect.minY
                anchorAlbumIndex = layout.firstAlbumIndex(atOrBelowY: topY)
            }
        }

        super.setFrameSize(newSize)

        if let anchorAlbumIndex,
           let layout = collectionViewLayout as? AlbumGridCollectionLayout {
            layout.prepare()
            if let newFrame = layout.cardFrame(at: anchorAlbumIndex),
               let clipView = enclosingScrollView?.contentView {
                let maxOriginY = max(0, layout.collectionViewContentSize.height - clipView.bounds.height)
                let targetY = min(maxOriginY, max(0, newFrame.minY - 10))
                clipView.setBoundsOrigin(NSPoint(x: 0, y: targetY))
            }
        }
    }
}

final class AlbumGridCollectionLayout: NSCollectionViewLayout {
    struct RowSpan {
        let minY: CGFloat
        let maxY: CGFloat
        let startIndex: Int
        let endIndex: Int
    }

    var albums: [DigitalAlbum] = [] {
        didSet { invalidateLayout() }
    }
    var expandedAlbumIndex: Int? {
        didSet {
            if expandedAlbumIndex != oldValue {
                invalidateLayout()
            }
        }
    }
    var drawerHeight: CGFloat = 240

    private var preparedColumns = 1
    private var preparedCardWidth: CGFloat = 0
    private var preparedSpacing: CGFloat = 12
    private var needsPreparation = true
    private var cachedDrawerAttr: NSCollectionViewLayoutAttributes?
    private var rowSpans: [RowSpan] = []
    private var cachedContentSize: NSSize = .zero
    private var lastPreparedWidth: CGFloat = 0

    func columnsCount(forWidth width: CGFloat) -> Int {
        guard width > 0 else { return 1 }
        let horizontalPadding: CGFloat = 12
        let availableWidth = max(152, width - horizontalPadding * 2)
        let spacing: CGFloat = width >= 1200 ? 14 : 12
        let targetMinCardWidth: CGFloat = {
            if width >= 1650 { return 216 }
            if width >= 1300 { return 194 }
            if width >= 1000 { return 174 }
            return 152
        }()
        return max(1, Int((availableWidth + spacing) / (targetMinCardWidth + spacing)))
    }

    func cardFrame(at index: Int) -> CGRect? {
        guard index >= 0, index < albums.count,
              index / preparedColumns < rowSpans.count else { return nil }
        let row = rowSpans[index / preparedColumns]
        return CGRect(x: 12 + CGFloat(index % preparedColumns) * (preparedCardWidth + preparedSpacing),
                      y: row.minY, width: preparedCardWidth, height: row.maxY - row.minY)
    }

    func firstAlbumIndex(atOrBelowY y: CGFloat) -> Int? {
        for span in rowSpans where span.maxY >= y {
            return span.startIndex
        }
        return rowSpans.last?.startIndex
    }

    override var collectionViewContentSize: NSSize {
        cachedContentSize
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        abs(newBounds.width - lastPreparedWidth) > 0.25
    }

    override func invalidateLayout() {
        needsPreparation = true
        super.invalidateLayout()
    }

    override func prepare() {
        guard let collectionView else { return }
        let width = collectionView.bounds.width
        guard needsPreparation || width != lastPreparedWidth else { return }
        needsPreparation = false
        lastPreparedWidth = width
        rowSpans.removeAll(keepingCapacity: true)
        cachedDrawerAttr = nil

        guard width > 0, !albums.isEmpty else {
            cachedContentSize = NSSize(width: width, height: 0)
            return
        }

        let horizontalPadding: CGFloat = 12
        let availableWidth = max(152, width - horizontalPadding * 2)
        let spacing: CGFloat = width >= 1200 ? 14 : 12
        let cols = columnsCount(forWidth: width)
        let cardWidth = floor((availableWidth - spacing * CGFloat(cols - 1)) / CGFloat(cols))
        let inset: CGFloat = 7
        let artworkSize = max(96, cardWidth - inset * 2)
        let baseCardHeight = inset * 2 + artworkSize + 6 + 16 + 4 + 14

        preparedColumns = cols
        preparedCardWidth = cardWidth
        preparedSpacing = spacing

        var currentY: CGFloat = 10
        let expandedRow = expandedAlbumIndex.map { $0 / cols }

        for row in stride(from: 0, to: albums.count, by: cols) {
            let rowIdx = row / cols
            let rowEnd = min(row + cols, albums.count)
            var rowHasStats = false
            for idx in row..<rowEnd {
                if albums[idx].userRating > 0 || albums[idx].playCount > 0 {
                    rowHasStats = true
                    break
                }
            }
            let cardHeight = baseCardHeight + (rowHasStats ? 18 : 0)
            let rowMinY = currentY

            let rowMaxY = currentY + cardHeight
            rowSpans.append(RowSpan(minY: rowMinY, maxY: rowMaxY, startIndex: row, endIndex: rowEnd))
            currentY = rowMaxY

            if expandedRow == rowIdx {
                currentY += spacing + 2
                let dHeight = max(120, drawerHeight)
                let drawerAttr = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: 0, section: 1))
                drawerAttr.frame = NSRect(x: horizontalPadding, y: currentY, width: availableWidth, height: dHeight)
                cachedDrawerAttr = drawerAttr
                currentY += dHeight
            }

            currentY += spacing + 4
        }

        cachedContentSize = NSSize(width: width, height: currentY + 160)
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        var result: [NSCollectionViewLayoutAttributes] = []
        for span in rowSpans {
            if span.maxY < rect.minY { continue }
            if span.minY > rect.maxY { break }
            for idx in span.startIndex..<span.endIndex {
                if let attr = layoutAttributesForItem(at: IndexPath(item: idx, section: 0)) {
                    result.append(attr)
                }
            }
        }
        if let drawerAttr = cachedDrawerAttr, drawerAttr.frame.intersects(rect) {
            result.append(drawerAttr)
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        if indexPath.section == 1 {
            return cachedDrawerAttr
        }
        guard indexPath.section == 0, let frame = cardFrame(at: indexPath.item) else { return nil }
        let attr = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attr.frame = frame
        return attr
    }
}

private final class AlbumGridCardCollectionItem: NSCollectionViewItem {
    private var cardView: AlbumGridCardNSView!

    override func loadView() {
        let v = AlbumGridCardNSView()
        self.cardView = v
        self.view = v
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cardView?.prepareForReuse()
    }

    func configure(
        album: DigitalAlbum,
        isSelected: Bool,
        downloadState: AlbumDownloadState,
        customImage: NSImage?,
        isEnriched: Bool,
        coverRevision: Int,
        isChristmasTheme: Bool,
        navidrome: NavidromeServerManager,
        localLibrary: LocalMusicLibraryManager,
        onSelect: @escaping (DigitalAlbum) -> Void
    ) {
        cardView.configure(
            album: album,
            isSelected: isSelected,
            downloadState: downloadState,
            customImage: customImage,
            isEnriched: isEnriched,
            coverRevision: coverRevision,
            isChristmasTheme: isChristmasTheme,
            navidrome: navidrome,
            localLibrary: localLibrary,
            onSelect: onSelect
        )
    }
}

private final class AlbumGridCardNSView: NSView {
    private var album: DigitalAlbum?
    private var onSelect: ((DigitalAlbum) -> Void)?
    private var trackingClick = false

    private var lastAlbumID: String?
    private var lastTitle: String?
    private var lastSubtitle: String?
    private var lastStatsText: String?
    private var lastIsSelected: Bool?
    private var lastDownloadState: AlbumDownloadState?
    private var lastIsChristmasTheme: Bool = false
    private var lastSnowCapWidth: CGFloat = 0
    private var currentArtworkKey: String?
    private var artworkLoadTask: Task<Void, Never>?

    private let artworkContainer = NonInteractiveView()
    private let artworkFillView = NonInteractiveView()
    private let artworkPlaceholderView = NSImageView()
    private let snowCapLayer = CAShapeLayer()
    private let badgeImageView = NSImageView()
    private let badgeSpinner = NSProgressIndicator()
    private let titleLabel = NonInteractiveTextField(labelWithString: "")
    private let subtitleLabel = NonInteractiveTextField(labelWithString: "")
    private let statsLabel = NonInteractiveTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.backgroundColor = AlbumGridAssets.cardNormalBgCG
        layer?.borderColor = AlbumGridAssets.cardNormalBorderCG
        layer?.borderWidth = 0.6

        artworkContainer.wantsLayer = true
        artworkContainer.layer?.cornerRadius = 5
        artworkContainer.layer?.masksToBounds = true
        artworkContainer.layer?.borderWidth = 0.75
        artworkContainer.layer?.borderColor = AlbumGridAssets.artNormalBorderCG
        artworkContainer.layer?.backgroundColor = AlbumGridAssets.artPlaceholderLocalBgCG
        addSubview(artworkContainer)

        artworkPlaceholderView.imageScaling = .scaleProportionallyDown
        artworkPlaceholderView.contentTintColor = AlbumGridAssets.placeholderIconTint
        artworkContainer.addSubview(artworkPlaceholderView)

        artworkFillView.wantsLayer = true
        artworkFillView.layer?.contentsGravity = .resizeAspectFill
        artworkFillView.layer?.masksToBounds = true
        artworkContainer.addSubview(artworkFillView)

        badgeImageView.imageScaling = .scaleProportionallyDown
        badgeImageView.isHidden = true
        artworkContainer.addSubview(badgeImageView)

        badgeSpinner.style = .spinning
        badgeSpinner.controlSize = .mini
        badgeSpinner.isDisplayedWhenStopped = false
        badgeSpinner.isHidden = true
        artworkContainer.addSubview(badgeSpinner)

        snowCapLayer.fillColor = NSColor.white.cgColor
        snowCapLayer.strokeColor = NSColor(srgbRed: 0.72, green: 0.84, blue: 0.94, alpha: 0.65).cgColor
        snowCapLayer.lineWidth = 0.6
        snowCapLayer.shadowColor = NSColor.black.cgColor
        snowCapLayer.shadowOpacity = 0.22
        snowCapLayer.shadowRadius = 1.5
        snowCapLayer.shadowOffset = CGSize(width: 0, height: -1)
        snowCapLayer.isHidden = true
        snowCapLayer.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(snowCapLayer)

        titleLabel.font = AlbumGridAssets.titleFont
        titleLabel.textColor = TrackTableAssets.lcdTextNS
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        addSubview(titleLabel)

        subtitleLabel.font = AlbumGridAssets.subtitleFont
        subtitleLabel.textColor = TrackTableAssets.lcdTextDimNS
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        addSubview(subtitleLabel)

        statsLabel.font = AlbumGridAssets.statsFont
        statsLabel.textColor = TrackTableAssets.lcdTextDimNS
        statsLabel.lineBreakMode = .byTruncatingTail
        statsLabel.maximumNumberOfLines = 1
        statsLabel.isHidden = true
        addSubview(statsLabel)
    }

    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
        super.prepareForReuse()
        artworkLoadTask?.cancel()
        artworkLoadTask = nil
        currentArtworkKey = nil
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 7
        let artworkSize = max(96, bounds.width - inset * 2)
        artworkContainer.frame = NSRect(x: inset, y: inset, width: artworkSize, height: artworkSize)
        artworkFillView.frame = artworkContainer.bounds
        let iconSize = artworkSize * 0.36
        artworkPlaceholderView.frame = NSRect(
            x: (artworkSize - iconSize) * 0.5,
            y: (artworkSize - iconSize) * 0.5,
            width: iconSize,
            height: iconSize
        )
        badgeImageView.frame = NSRect(x: artworkSize - 24, y: 6, width: 18, height: 18)
        badgeSpinner.frame = NSRect(x: artworkSize - 22, y: 6, width: 16, height: 16)
        updateSnowCapLayer(artworkFrame: artworkContainer.frame)

        var y = inset + artworkSize + 6
        titleLabel.frame = NSRect(x: inset, y: y, width: artworkSize, height: 16)
        y += 18
        subtitleLabel.frame = NSRect(x: inset, y: y, width: artworkSize, height: 14)
        y += 18
        statsLabel.frame = NSRect(x: inset, y: y, width: artworkSize, height: 14)
    }

    func configure(
        album: DigitalAlbum,
        isSelected: Bool,
        downloadState: AlbumDownloadState,
        customImage: NSImage?,
        isEnriched: Bool,
        coverRevision: Int,
        isChristmasTheme: Bool,
        navidrome: NavidromeServerManager,
        localLibrary: LocalMusicLibraryManager,
        onSelect: @escaping (DigitalAlbum) -> Void
    ) {
        self.album = album
        self.onSelect = onSelect
        if lastIsChristmasTheme != isChristmasTheme || lastAlbumID != album.id {
            lastIsChristmasTheme = isChristmasTheme
            lastSnowCapWidth = 0
            updateSnowCapLayer(artworkFrame: artworkContainer.frame)
        }

        let subtitle = album.artist + (album.year.map { " · \($0)" } ?? "")
        if lastTitle != album.title {
            lastTitle = album.title
            titleLabel.stringValue = album.title
        }
        if lastSubtitle != subtitle {
            lastSubtitle = subtitle
            subtitleLabel.stringValue = subtitle
        }

        let statsText: String? = {
            var parts: [String] = []
            if album.userRating > 0 { parts.append("★ \(album.userRating)") }
            if album.playCount > 0 { parts.append("▶ \(album.playCount)") }
            return parts.isEmpty ? nil : parts.joined(separator: "  ")
        }()
        if lastStatsText != statsText {
            lastStatsText = statsText
            if let statsText {
                statsLabel.stringValue = statsText
                statsLabel.isHidden = false
            } else {
                statsLabel.isHidden = true
            }
        }

        if lastIsSelected != isSelected {
            lastIsSelected = isSelected
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.backgroundColor = isSelected ? AlbumGridAssets.cardSelectedBgCG : AlbumGridAssets.cardNormalBgCG
            layer?.borderColor = isSelected ? AlbumGridAssets.cardSelectedBorderCG : AlbumGridAssets.cardNormalBorderCG
            layer?.borderWidth = isSelected ? 1.25 : 0.6
            artworkContainer.layer?.borderColor = isSelected ? AlbumGridAssets.artSelectedBorderCG : AlbumGridAssets.artNormalBorderCG
            artworkContainer.layer?.borderWidth = isSelected ? 1.5 : 0.75
            CATransaction.commit()
        }

        if lastDownloadState != downloadState {
            lastDownloadState = downloadState
            switch downloadState {
            case .downloaded:
                badgeSpinner.stopAnimation(nil)
                badgeSpinner.isHidden = true
                badgeImageView.image = AlbumGridAssets.badgeDownloadedImage
                badgeImageView.contentTintColor = nil
                badgeImageView.isHidden = false
            case .partiallyDownloaded:
                badgeSpinner.stopAnimation(nil)
                badgeSpinner.isHidden = true
                badgeImageView.image = AlbumGridAssets.badgePartialImage
                badgeImageView.contentTintColor = .white
                badgeImageView.isHidden = false
            case .downloading:
                badgeImageView.isHidden = true
                badgeSpinner.isHidden = false
                badgeSpinner.startAnimation(nil)
            case .notDownloaded:
                badgeSpinner.stopAnimation(nil)
                badgeSpinner.isHidden = true
                badgeImageView.isHidden = true
            }
        }

        configureArtwork(
            for: album,
            customImage: customImage,
            isEnriched: isEnriched,
            coverRevision: coverRevision,
            navidrome: navidrome
        )
        lastAlbumID = album.id
    }

    private func configureArtwork(
        for album: DigitalAlbum,
        customImage: NSImage?,
        isEnriched: Bool,
        coverRevision: Int,
        navidrome: NavidromeServerManager
    ) {
        let key: String = {
            switch album.source {
            case .local:
                return "local|\(album.id)|\(album.localArtworkURL?.path ?? "")|480"
            case .navidrome:
                return "\(navidrome.thumbnailCacheKey(albumID: album.id, coverArtID: album.coverArtID))|rev:\(coverRevision)|enr:\(isEnriched)"
            }
        }()

        let directImage: NSImage? = {
            if let customImage { return customImage }
            switch album.source {
            case .local:
                return ThumbnailImageCache.shared.image(for: key)
            case .navidrome:
                return navidrome.albumFrontCovers[album.id]
                    ?? ThumbnailImageCache.shared.image(for: navidrome.thumbnailCacheKey(albumID: album.id, coverArtID: album.coverArtID))
            }
        }()

        if let directImage {
            artworkLoadTask?.cancel()
            artworkLoadTask = nil
            currentArtworkKey = key
            artworkFillView.isHidden = false
            artworkFillView.layer?.contents = directImage
            artworkPlaceholderView.isHidden = true
            return
        }

        if currentArtworkKey == key {
            return
        }

        artworkLoadTask?.cancel()
        currentArtworkKey = key
        artworkFillView.layer?.contents = nil
        artworkFillView.isHidden = true
        artworkPlaceholderView.isHidden = false

        let isLocal = (album.source == .local)
        artworkContainer.layer?.backgroundColor = isLocal ? AlbumGridAssets.artPlaceholderLocalBgCG : AlbumGridAssets.artPlaceholderRemoteBgCG
        artworkPlaceholderView.image = isLocal ? AlbumGridAssets.artworkPlaceholderDiscImage : AlbumGridAssets.artworkPlaceholderRemoteImage

        let albumID = album.id
        let coverArtID = album.coverArtID
        let localURL = album.localArtworkURL

        artworkLoadTask = Task { @MainActor [weak self] in
            let loaded: NSImage?
            switch album.source {
            case .local:
                let cg = await Task.detached(priority: .utility) { () -> CGImage? in
                    if let archived = MetadataArchiveStore.shared.loadDigitalAlbumFrontCover(for: album, maxPixelSize: 480) {
                        return archived
                    }
                    guard !Task.isCancelled else { return nil }
                    return localURL.flatMap { MetadataArchiveStore.loadThumbnail(from: $0, maxPixelSize: 480) }
                }.value
                if let cg {
                    let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    ThumbnailImageCache.shared.store(img, for: key)
                    loaded = img
                } else {
                    loaded = nil
                }
            case .navidrome:
                loaded = await navidrome.thumbnailImage(albumID: albumID, coverArtID: coverArtID)
            }

            guard let self, !Task.isCancelled, self.currentArtworkKey == key else { return }
            self.artworkLoadTask = nil
            if let loaded {
                self.artworkFillView.isHidden = false
                self.artworkFillView.layer?.contents = loaded
                self.artworkPlaceholderView.isHidden = true
            }
        }
    }

    private func updateSnowCapLayer(artworkFrame: NSRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        snowCapLayer.isHidden = !lastIsChristmasTheme || artworkFrame.width < 20
        if lastIsChristmasTheme && artworkFrame.width >= 20 {
            let capHeight: CGFloat = 8.0
            let capFrame = CGRect(x: artworkFrame.minX, y: artworkFrame.minY - 2, width: artworkFrame.width, height: capHeight)
            snowCapLayer.frame = capFrame
            if abs(lastSnowCapWidth - artworkFrame.width) > 0.5 || snowCapLayer.path == nil {
                lastSnowCapWidth = artworkFrame.width
                let seed = album?.title.hashValue ?? 0
                snowCapLayer.path = SnowDriftPathBuilder.cgPath(
                    width: artworkFrame.width,
                    height: capHeight,
                    cornerRadius: 5,
                    seed: seed,
                    flipped: true
                )
            }
        }
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        trackingClick = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { trackingClick = false }
        guard trackingClick, let album else { return }
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) {
            onSelect?(album)
        }
    }
}

private final class AlbumGridDrawerCollectionItem: NSCollectionViewItem {
    private var drawerView: AlbumGridDrawerNSView!

    override func loadView() {
        let v = AlbumGridDrawerNSView()
        self.drawerView = v
        self.view = v
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        drawerView?.resetForReuse()
    }

    func configure(rootView: AnyView, onHeightChange: @escaping (CGFloat) -> Void) {
        drawerView.configure(rootView: rootView, onHeightChange: onHeightChange)
    }
}

private final class AlbumGridDrawerNSView: NSView {
    private let hostingView = NSHostingView(rootView: AnyView(EmptyView()))
    private var onHeightChange: ((CGFloat) -> Void)?
    private var lastReportedHeight: CGFloat = 0

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        hostingView.translatesAutoresizingMaskIntoConstraints = true
        addSubview(hostingView)
    }

    required init?(coder: NSCoder) { nil }

    func resetForReuse() {
        lastReportedHeight = 0
    }

    func configure(rootView: AnyView, onHeightChange: @escaping (CGFloat) -> Void) {
        self.onHeightChange = onHeightChange
        hostingView.rootView = rootView
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        hostingView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(1, bounds.height))
        let fitted = ceil(hostingView.fittingSize.height)
        if fitted > 40 && (abs(fitted - lastReportedHeight) > 1.0 || abs(fitted - bounds.height) > 1.0) {
            lastReportedHeight = fitted
            onHeightChange?(fitted)
        }
    }
}
