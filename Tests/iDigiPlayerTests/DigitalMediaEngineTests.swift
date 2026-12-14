import Testing
import Foundation
import CoreAudio
import CoreGraphics
import AppKit
import QuartzCore
import SwiftUI
@testable import iDigiPlayer

@Suite("Digital Media Library & Navidrome Engine Tests")
struct DigitalMediaEngineTests {

    @Test("Surface layers retain the same backing texture through live resize")
    @MainActor
    func testSurfaceLayerResize() throws {
        let view = SurfaceGradientNSView()
        let image = SurfaceGradientTexture.silver
        view.setImage(image)
        let layer = try #require(view.layer)
        for size in [NSSize(width: 1100, height: 760), NSSize(width: 2200, height: 1200)] {
            view.setFrameSize(size)
            view.layoutSubtreeIfNeeded()
            view.setImage(image)
            #expect((layer.contents as AnyObject?) === image)
            #expect(view.layerContentsRedrawPolicy == .never)
            #expect(layer.contentsGravity == .resize)
            #expect(view.hitTest(.zero) == nil)
        }
        view.setImage(SurfaceGradientTexture.lcd)
        #expect((layer.contents as AnyObject?) === SurfaceGradientTexture.lcd)
    }

    @Test("Cached surface textures preserve gradient colors when stretched")
    @MainActor
    func testSurfaceGradientTextures() throws {
        let palettes: [(CGImage, [Color])] = [
            (SurfaceGradientTexture.lcd, [HiFiColors.lcdGlassTop, HiFiColors.lcdGlassBottom]),
            (SurfaceGradientTexture.silver, [
                Color(red: 226/255, green: 230/255, blue: 236/255),
                Color(red: 208/255, green: 214/255, blue: 222/255),
                Color(red: 190/255, green: 197/255, blue: 206/255),
                Color(red: 232/255, green: 236/255, blue: 242/255)
            ])
        ]
        for (texture, colors) in palettes {
            for height: CGFloat in [160, 900] {
                let reference = ImageRenderer(content: LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
                    .frame(width: 120, height: height))
                let cached = ImageRenderer(content: Image(decorative: texture, scale: 1).resizable().interpolation(.medium)
                    .frame(width: 120, height: height))
                let expected = NSBitmapImageRep(cgImage: try #require(reference.cgImage))
                let actual = NSBitmapImageRep(cgImage: try #require(cached.cgImage))
                for fraction in [0.01, 0.25, 0.5, 0.75, 0.99] {
                    let y = Int(height * fraction)
                    let a = try #require(actual.colorAt(x: 60, y: y)?.usingColorSpace(.sRGB))
                    let e = try #require(expected.colorAt(x: 60, y: y)?.usingColorSpace(.sRGB))
                    #expect(abs(a.redComponent - e.redComponent) < 0.015)
                    #expect(abs(a.greenComponent - e.greenComponent) < 0.015)
                    #expect(abs(a.blueComponent - e.blueComponent) < 0.015)
                }
            }
        }
    }

    @Test("Album grid preserves row geometry and drawer placement across resize")
    @MainActor
    func testAlbumGridResizeGeometry() throws {
        let collection = NSCollectionView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        let layout = AlbumGridCollectionLayout()
        collection.collectionViewLayout = layout
        layout.albums = (0..<2000).map {
            DigitalAlbum(id: "\($0)", title: "Album", artist: "Artist", trackCount: 0,
                         duration: 0, userRating: $0 == 0 ? 4 : 0, source: .local)
        }
        layout.expandedAlbumIndex = 0
        layout.drawerHeight = 240
        for width: CGFloat in [900, 1400, 700] {
            collection.setFrameSize(NSSize(width: width, height: 600))
            layout.prepare()
            let columns = layout.columnsCount(forWidth: width)
            let first = try #require(layout.cardFrame(at: 0))
            let neighbor = try #require(layout.cardFrame(at: 1))
            let nextRow = try #require(layout.cardFrame(at: columns))
            let drawer = try #require(layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 1)))
            #expect(first.minY == neighbor.minY)
            #expect(first.height == neighbor.height)
            #expect(first.height == nextRow.height + 18)
            #expect(drawer.frame.minY > first.maxY)
            #expect(nextRow.minY > drawer.frame.maxY)
            let visible = layout.layoutAttributesForElements(in: NSRect(x: 0, y: 0, width: width, height: 600))
            #expect(visible.count < 50)
            for attribute in visible where attribute.indexPath?.section == 0 {
                let index = try #require(attribute.indexPath).item
                #expect(attribute.frame == layout.cardFrame(at: index))
            }
            let size = layout.collectionViewContentSize
            layout.prepare()
            #expect(layout.collectionViewContentSize == size)
        }
        layout.albums = []
        layout.prepare()
        #expect(layout.collectionViewContentSize.height == 0)
        #expect(layout.cardFrame(at: 0) == nil)
    }

    @Test("Core Animation disc preserves phase through pause/resume and resets on artwork changes")
    @MainActor
    func testCoreAnimationDiscTiming() throws {
        let view = DigitalSpinningDiscNSView()
        let image = NSImage(cgImage: try #require(makeSolidCGImage(width: 16, height: 16)),
                            size: NSSize(width: 16, height: 16))
        let start = CACurrentMediaTime()
        view.update(image: image, isSpinning: true, mediaTime: start)
        let rotation = try #require(view.discLayer.animation(forKey: "discRotation") as? CABasicAnimation)
        #expect(rotation.keyPath == "transform.rotation.z")
        #expect(rotation.duration == 4)
        #expect(rotation.repeatCount == .infinity)
        #expect(!rotation.isRemovedOnCompletion)

        view.update(image: image, isSpinning: false, mediaTime: start + 1.25)
        #expect(view.discLayer.speed == 0)
        #expect(abs(view.discLayer.timeOffset - 1.25) < 0.00001)
        #expect(abs(view.discLayer.convertTime(start + 20, from: nil) - 1.25) < 0.00001)
        // Repeated parent updates while paused must not reset the frozen phase.
        view.update(image: image, isSpinning: false, mediaTime: start + 25)
        #expect(abs(view.discLayer.timeOffset - 1.25) < 0.00001)
        view.update(image: image, isSpinning: true, mediaTime: start + 30)
        #expect(abs(view.discLayer.convertTime(start + 30, from: nil) - 1.25) < 0.00001)
        #expect(abs(view.discLayer.convertTime(start + 31, from: nil) - 2.25) < 0.00001)
        view.update(image: image, isSpinning: false, mediaTime: start + 31)
        #expect(abs(view.discLayer.timeOffset - 2.25) < 0.00001)

        let replacement = NSImage(size: NSSize(width: 16, height: 16))
        view.update(image: replacement, isSpinning: false, mediaTime: start + 40)
        #expect(view.discLayer.timeOffset == 0)
        #expect(view.discLayer.speed == 0)
        view.update(image: replacement, isSpinning: true, mediaTime: start + 50)
        #expect(abs(view.discLayer.convertTime(start + 51, from: nil) - 1) < 0.00001)
        view.update(image: image, isSpinning: true, mediaTime: start + 60)
        #expect(abs(view.discLayer.convertTime(start + 60, from: nil)) < 0.00001)
    }

    @Test("Thumbnail hits are synchronous and Navidrome indexes and archived tracks stay consistent")
    @MainActor
    func testSynchronousThumbnailsAndNavidromeIndex() async throws {
        let suiteName = "SyncThumb_\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MetadataArchiveStore(rootDirectory: root)
        let config = NavidromeServerConfig(id: UUID(), name: "Test",
            baseURL: URL(string: "https://example.invalid")!, username: "test")
        let client = NavidromeClient(config: config, passwordOverride: "test")
        let manager = NavidromeServerManager(archiveStore: store, loadSavedConfiguration: false, userDefaults: defaults)
        let track = DigitalTrack(id: "song", title: "Song", artist: "Artist", album: "Album",
            albumID: "album", trackNumber: 1, discNumber: 1, duration: 12, fileExtension: "flac",
            source: .navidrome(serverID: config.id))
        let full = DigitalAlbum(id: "album", title: "Album", artist: "Artist", trackCount: 1,
            duration: 12, source: track.source, tracks: [track])
        var summary = full
        summary.tracks = []
        manager.configureForTesting(config: config, client: client, albums: [summary])
        #expect(manager.album(withID: full.id) == summary)
        #expect(manager.album(withID: "missing") == nil)
        store.saveDigitalAlbum(full, resolvedTracks: [], releaseID: nil, releaseGroupID: nil,
            candidateReleaseIDs: nil, coverLookupDone: true, frontCoverCG: nil, discCG: nil, backdropCG: nil,
            archivedAsNavidromeOriginal: true)
        #expect(manager.cachedOrSummaryAlbum(for: summary).tracks == [track])
        // Memory hydration remains available without any files or asynchronous work.
        try FileManager.default.removeItem(at: root)
        #expect(manager.cachedOrSummaryAlbum(for: summary).tracks == [track])
        let renamed = DigitalAlbum(id: summary.id, title: "Renamed", artist: summary.artist,
            trackCount: 1, duration: 12, source: summary.source, tracks: [])
        manager.configureForTesting(config: config, client: client, albums: [renamed])
        #expect(manager.album(withID: full.id)?.title == "Renamed")
        manager.configureForTesting(config: config, client: client, albums: [])
        #expect(manager.album(withID: full.id) == nil)
        #expect(manager.cachedOrSummaryAlbum(for: summary).tracks.isEmpty)

        let key = manager.thumbnailCacheKey(albumID: full.id, coverArtID: nil)
        let image = NSImage(cgImage: try #require(makeSolidCGImage(width: 8, height: 8)), size: NSSize(width: 8, height: 8))
        ThumbnailImageCache.shared.store(image, for: key)
        defer { ThumbnailImageCache.shared.removeImage(for: key) }
        #expect(ThumbnailImageCache.shared.image(for: key) === image)
        #expect(await manager.thumbnailImage(albumID: full.id, coverArtID: nil) === image)
        ThumbnailImageCache.shared.removeImage(for: key)
        #expect(ThumbnailImageCache.shared.image(for: key) == nil)
    }

    @Test("SubsonicAuthTokenGenerator matches MD5(password + salt) specification")
    func testSubsonicAuthTokenGenerator() {
        // Classic Subsonic API documentation vector: md5("sesame" + "c19b2d")
        let vector1 = SubsonicAuthTokenGenerator.makeToken(password: "sesame", customSalt: "c19b2d")
        #expect(vector1.salt == "c19b2d")
        #expect(vector1.token == "26719a1196d2a940705a59634eb18eab")

        // Random salt generation produces 16 lowercase hex chars (8 random bytes) and 32-char MD5 hex
        let randomResult = SubsonicAuthTokenGenerator.makeToken(password: "secret-pass")
        #expect(randomResult.salt.count == 16)
        #expect(randomResult.token.count == 32)
        let recomputed = SubsonicAuthTokenGenerator.makeToken(password: "secret-pass", customSalt: randomResult.salt)
        #expect(recomputed.token == randomResult.token)
    }

    @Test("NavidromeClient builds OpenSubsonic endpoint and stream URLs accurately")
    func testNavidromeClientURLGeneration() async throws {
        let serverID = UUID()
        let config = NavidromeServerConfig(
            id: serverID,
            name: "Studio Navidrome",
            baseURL: URL(string: "https://music.example.com")!,
            username: "audiophile",
            streamFormat: .raw,
            maxBitRateKbps: 0
        )
        let client = NavidromeClient(config: config, passwordOverride: "sesame")

        // 1. Test buildEndpointURL with deterministic salt
        let pingURL = try await client.buildEndpointURL(
            endpoint: "ping",
            extraQueryItems: [URLQueryItem(name: "extra", value: "1")],
            customSalt: "c19b2d"
        )
        let pingComponents = try #require(URLComponents(url: pingURL, resolvingAgainstBaseURL: false))
        #expect(pingComponents.scheme == "https")
        #expect(pingComponents.host == "music.example.com")
        #expect(pingComponents.path == "/rest/ping.view")

        let pingItems = Dictionary(
            uniqueKeysWithValues: (pingComponents.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )
        #expect(pingItems["u"] == "audiophile")
        #expect(pingItems["s"] == "c19b2d")
        #expect(pingItems["t"] == "26719a1196d2a940705a59634eb18eab")
        #expect(pingItems["v"] == NavidromeClient.apiVersion)
        #expect(pingItems["c"] == NavidromeClient.clientIdentifier)
        #expect(pingItems["f"] == "json")
        #expect(pingItems["extra"] == "1")

        // 2. Test streamURL in bit-perfect .raw mode (no maxBitRate or estimateContentLength)
        let rawStreamURL = try await client.streamURL(forTrackID: "trk-42")
        let rawComponents = try #require(URLComponents(url: rawStreamURL, resolvingAgainstBaseURL: false))
        #expect(rawComponents.path == "/rest/stream.view")
        let rawItems = Dictionary(
            uniqueKeysWithValues: (rawComponents.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )
        #expect(rawItems["id"] == "trk-42")
        #expect(rawItems["format"] == "raw")
        #expect(rawItems["maxBitRate"] == nil)
        #expect(rawItems["estimateContentLength"] == nil)

        // 3. Test streamURL with transcoded .opus format and maxBitRateKbps
        let opusStreamURL = try await client.streamURL(
            forTrackID: "trk-99",
            format: .opus,
            maxBitRateKbps: 192
        )
        let opusComponents = try #require(URLComponents(url: opusStreamURL, resolvingAgainstBaseURL: false))
        let opusItems = Dictionary(
            uniqueKeysWithValues: (opusComponents.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )
        #expect(opusItems["id"] == "trk-99")
        #expect(opusItems["format"] == "opus")
        #expect(opusItems["maxBitRate"] == "192")
        #expect(opusItems["estimateContentLength"] == "true")
    }

    @Test("LocalMusicLibraryManager extracts metadata and folder artwork from synthetic WAV in Artist/Album directory")
    func testLocalMetadataExtractionOnSyntheticWAV() throws {
        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory.appendingPathComponent("iDigiPlayer_DigitalTest_\(UUID().uuidString)", isDirectory: true)
        let albumDir = rootDir
            .appendingPathComponent("Test Artist", isDirectory: true)
            .appendingPathComponent("Test Album", isDirectory: true)
        try fm.createDirectory(at: albumDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: rootDir) }

        let coverURL = albumDir.appendingPathComponent("cover.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: coverURL)

        let wavURL = albumDir.appendingPathComponent("03 - Neon Horizon.wav")
        let wavData = makeSyntheticStereoWAV(sampleRate: 44_100, durationSeconds: 1.0)
        try wavData.write(to: wavURL)

        let track = try #require(
            LocalMusicLibraryManager.extractTrackMetadata(
                fileURL: wavURL,
                fileSize: Int64(wavData.count),
                folderArtworkURL: coverURL
            )
        )

        #expect(track.title == "Neon Horizon")
        #expect(track.trackNumber == 3)
        #expect(track.artist == "Test Artist")
        #expect(track.album == "Test Album")
        #expect(track.albumArtist == "Test Artist")
        #expect(track.sampleRate == 44_100)
        #expect(track.bitDepth == 16)
        #expect(track.channelCount == 2)
        #expect(abs(track.duration - 1.0) < 0.05)
        #expect(track.fileExtension == "wav")
        #expect(track.localFileURL == wavURL)
        #expect(track.localArtworkURL == coverURL)
        #expect(track.addedAt != nil)
        #expect(track.source == .local)
        #expect(track.audioQualitySummary == "16-bit / 44.1 kHz WAV")
    }

    @Test("DigitalTrack formatting and AppPlayerMode identifiers")
    func testDigitalTrackFormattingAndModes() {
        #expect(AppPlayerMode.opticalCD.shortTitle == "CD DECK")
        #expect(AppPlayerMode.digitalLibrary.shortTitle == "DIGITAL")

        let hiResTrack = DigitalTrack(
            id: "1",
            title: "Hi-Res Track",
            artist: "Artist",
            album: "Album",
            albumID: "alb1",
            duration: 245.2,
            sampleRate: 96_000,
            bitDepth: 24,
            fileExtension: "FLAC",
            source: .local
        )
        #expect(hiResTrack.formattedDuration == "04:05")
        #expect(hiResTrack.fileExtension == "flac")
        #expect(hiResTrack.audioQualitySummary == "24-bit / 96 kHz FLAC")

        let mp3Track = DigitalTrack(
            id: "2",
            title: "Lossy Track",
            artist: "Artist",
            album: "Album",
            albumID: "alb1",
            duration: 0,
            bitrateKbps: 320,
            sampleRate: 44_100,
            fileExtension: "mp3",
            source: .local
        )
        #expect(mp3Track.formattedDuration == "--:--")
        #expect(mp3Track.audioQualitySummary == "44.1 kHz · 320 kbps MP3")
    }

    @Test("MusicBrainz overlay applies album/track metadata on top of Navidrome while preserving audio specs")
    func testMusicBrainzOverlayPreservesNavidromeAudioSpecs() {
        let serverID = UUID()
        let navTrack1 = DigitalTrack(
            id: "nav-song-1",
            title: "01. bad_tag_track",
            artist: "Various",
            album: "unknown rip",
            albumArtist: "Various",
            albumID: "nav-alb-99",
            trackNumber: 1,
            discNumber: 1,
            year: 1999,
            genre: "Misc",
            duration: 215,
            bitrateKbps: 980,
            sampleRate: 44_100,
            bitDepth: 16,
            channelCount: 2,
            fileExtension: "flac",
            fileSize: 28_000_000,
            coverArtID: "al-99",
            replayGainTrackDB: -6.4,
            replayGainAlbumDB: -6.1,
            source: .navidrome(serverID: serverID)
        )
        let navTrack2 = DigitalTrack(
            id: "nav-song-2",
            title: "Disc 2 Track 1",
            artist: "Unknown",
            album: "unknown rip",
            albumID: "nav-alb-99",
            trackNumber: 1,
            discNumber: 2,
            duration: 180,
            sampleRate: 96_000,
            bitDepth: 24,
            fileExtension: "flac",
            source: .navidrome(serverID: serverID)
        )
        let navAlbum = DigitalAlbum(
            id: "nav-alb-99",
            title: "unknown rip",
            artist: "Various",
            year: 1999,
            genre: "Misc",
            trackCount: 2,
            duration: 395,
            coverArtID: "al-99",
            source: .navidrome(serverID: serverID),
            tracks: [navTrack1, navTrack2]
        )

        let mbResult = DigitalAlbumMusicBrainzResult(
            albumTitle: "Random Access Memories",
            artistName: "Daft Punk",
            year: 2013,
            genre: "Electronic",
            tracks: [
                MBResolvedTrackMetadata(
                    discNumber: 1,
                    trackNumber: 1,
                    title: "Give Life Back to Music",
                    artist: "Daft Punk",
                    recordingID: "mb-rec-1"
                ),
                MBResolvedTrackMetadata(
                    discNumber: 2,
                    trackNumber: 1,
                    title: "Contact",
                    artist: "Daft Punk feat. DJ Falcon",
                    recordingID: "mb-rec-2"
                )
            ],
            releaseID: "mb-rel-1234",
            releaseGroupID: "mb-rg-5678",
            frontCoverImage: nil,
            discImage: nil,
            ambientCoverBackdrop: nil
        )

        let enriched = navAlbum.applyingMusicBrainzOverlay(mbResult)
        #expect(enriched.id == "nav-alb-99")
        #expect(enriched.title == "Random Access Memories")
        #expect(enriched.artist == "Daft Punk")
        #expect(enriched.year == 2013)
        #expect(enriched.genre == "Electronic")
        #expect(enriched.musicBrainzID == "mb-rel-1234")
        #expect(enriched.source == .navidrome(serverID: serverID))

        #expect(enriched.tracks.count == 2)
        #expect(enriched.tracks[0].id == "nav-song-1")
        #expect(enriched.tracks[0].title == "Give Life Back to Music")
        #expect(enriched.tracks[0].artist == "Daft Punk")
        #expect(enriched.tracks[0].album == "Random Access Memories")
        #expect(enriched.tracks[0].albumArtist == "Daft Punk")
        #expect(enriched.tracks[0].musicBrainzID == "mb-rec-1")
        #expect(enriched.tracks[0].sampleRate == 44_100)
        #expect(enriched.tracks[0].bitDepth == 16)
        #expect(enriched.tracks[0].replayGainTrackDB == -6.4)

        #expect(enriched.tracks[1].id == "nav-song-2")
        #expect(enriched.tracks[1].discNumber == 2)
        #expect(enriched.tracks[1].title == "Contact")
        #expect(enriched.tracks[1].artist == "Daft Punk feat. DJ Falcon")
        #expect(enriched.tracks[1].sampleRate == 96_000)
        #expect(enriched.tracks[1].bitDepth == 24)
    }

    @Test("CDOnlineArtworkService ranks and parses MusicBrainz digital release candidates accurately")
    func testMusicBrainzSearchRankingAndParsing() {
        let wrongTrackCountCandidate: [String: Any] = [
            "id": "rel-wrong",
            "title": "Discovery",
            "status": "Bootleg",
            "artist-credit": [["name": "Daft Punk", "joinphrase": ""]],
            "media": [["format": "Vinyl", "track-count": 4]],
            "cover-art-archive": ["front": false, "count": 0]
        ]
        let matchingCDCandidate: [String: Any] = [
            "id": "rel-best",
            "title": "Discovery",
            "status": "Official",
            "artist-credit": [["name": "Daft Punk", "joinphrase": ""]],
            "media": [["format": "CD", "track-count": 14]],
            "cover-art-archive": ["front": true, "count": 3]
        ]

        let ranked = CDOnlineArtworkService.rankSearchReleaseCandidates(
            [wrongTrackCountCandidate, matchingCDCandidate],
            targetAlbum: "Discovery",
            targetArtist: "Daft Punk",
            expectedTrackCount: 14
        )
        #expect(ranked.first?.id == "rel-best")
        #expect((ranked.first?.score ?? 0) > (ranked.last?.score ?? 0))

        let releaseJSON: [String: Any] = [
            "id": "rel-best",
            "title": "Discovery",
            "date": "2001-03-13",
            "artist-credit": [
                ["name": "Daft Punk", "joinphrase": " & "],
                ["name": "Romanthony", "joinphrase": ""]
            ],
            "release-group": [
                "id": "rg-1",
                "first-release-date": "2001-02-26",
                "genres": [["name": "Electronic", "count": 12]]
            ],
            "media": [
                [
                    "position": 1,
                    "tracks": [
                        [
                            "position": 1,
                            "title": "One More Time",
                            "recording": [
                                "id": "rec-1",
                                "title": "One More Time",
                                "artist-credit": [["name": "Daft Punk", "joinphrase": ""]]
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let parsed = CDOnlineArtworkService.parseDigitalReleaseJSON(releaseJSON)
        #expect(parsed?.releaseID == "rel-best")
        #expect(parsed?.releaseGroupID == "rg-1")
        #expect(parsed?.albumTitle == "Discovery")
        #expect(parsed?.artistName == "Daft Punk & Romanthony")
        #expect(parsed?.year == 2001)
        #expect(parsed?.genre == "Electronic")
        #expect(parsed?.tracks.count == 1)
        #expect(parsed?.tracks.first?.title == "One More Time")
        #expect(parsed?.tracks.first?.recordingID == "rec-1")
    }

    @Test("MetadataArchiveStore saves album info, songs, cover/disc pictures in a subfolder and reloads across re-logins")
    func testMetadataArchiveSubfolderPersistenceAcrossRelogin() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("iDigiPlayer_ArchiveTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let sessionOneServerID = UUID()
        let configSessionOne = NavidromeServerConfig(
            id: sessionOneServerID,
            name: "Home Navidrome",
            baseURL: URL(string: "https://music.example.org/")!,
            username: "Listener"
        )

        let storeSessionOne = MetadataArchiveStore(rootDirectory: tempRoot)
        storeSessionOne.registerServerConfig(configSessionOne)

        let track1 = DigitalTrack(
            id: "song-101",
            title: "One More Time",
            artist: "Daft Punk",
            album: "Discovery",
            albumID: "alb-discovery",
            trackNumber: 1,
            discNumber: 1,
            year: 2001,
            genre: "Electronic",
            duration: 320,
            bitrateKbps: 1024,
            sampleRate: 44_100,
            bitDepth: 16,
            fileExtension: "flac",
            musicBrainzID: "rec-101",
            source: .navidrome(serverID: sessionOneServerID)
        )
        let fullAlbum = DigitalAlbum(
            id: "alb-discovery",
            title: "Discovery",
            artist: "Daft Punk",
            year: 2001,
            genre: "Electronic",
            trackCount: 1,
            duration: 320,
            coverArtID: "cov-1",
            musicBrainzID: "rel-discovery",
            source: .navidrome(serverID: sessionOneServerID),
            tracks: [track1]
        )

        let testCoverCG = try #require(makeSolidCGImage(width: 64, height: 64))
        let testDiscCG = try #require(makeSolidCGImage(width: 64, height: 64))
        let testBackdropCG = try #require(makeSolidCGImage(width: 64, height: 64))

        let subfolderURL = try #require(
            storeSessionOne.saveDigitalAlbum(
                fullAlbum,
                resolvedTracks: [
                    MBResolvedTrackMetadata(
                        discNumber: 1,
                        trackNumber: 1,
                        title: "One More Time",
                        artist: "Daft Punk",
                        recordingID: "rec-101"
                    )
                ],
                releaseID: "rel-discovery",
                releaseGroupID: "rg-discovery",
                candidateReleaseIDs: ["rel-discovery"],
                coverLookupDone: true,
                frontCoverCG: testCoverCG,
                discCG: testDiscCG,
                backdropCG: testBackdropCG
            )
        )
        storeSessionOne.saveCatalogSnapshot(albums: [fullAlbum], artists: [], for: configSessionOne)

        // Verify subfolder and all files were created inside Albums/
        #expect(subfolderURL.deletingLastPathComponent() == storeSessionOne.albumsDirectory)
        #expect(fm.fileExists(atPath: subfolderURL.appendingPathComponent("album.json").path))
        #expect(fm.fileExists(atPath: subfolderURL.appendingPathComponent("songs.json").path))
        #expect(fm.fileExists(atPath: subfolderURL.appendingPathComponent("cover.png").path))
        #expect(fm.fileExists(atPath: subfolderURL.appendingPathComponent("disc.png").path))
        #expect(fm.fileExists(atPath: subfolderURL.appendingPathComponent("backdrop.png").path))

        // Simulate app relaunch + re-login with trailing-slash differences and a brand-new UUID
        let sessionTwoServerID = UUID()
        let configSessionTwo = NavidromeServerConfig(
            id: sessionTwoServerID,
            name: "Home Navidrome",
            baseURL: URL(string: "https://music.example.org")!,
            username: "listener"
        )
        let storeSessionTwo = MetadataArchiveStore(rootDirectory: tempRoot)
        let restoredSnapshot = try #require(storeSessionTwo.loadCatalogSnapshot(for: configSessionTwo))
        #expect(restoredSnapshot.albums.count == 1)

        // Even with a fresh album summary (no tracks) under the new server UUID,
        // CDOnlineArtworkService + MetadataArchiveStore hit the exact same subfolder on disk.
        let freshSummaryFromServer = DigitalAlbum(
            id: "alb-discovery",
            title: "Discovery (Bad Tag)",
            artist: "Unknown",
            trackCount: 1,
            duration: 320,
            source: .navidrome(serverID: sessionTwoServerID),
            tracks: []
        )
        let loadedBundle = try #require(storeSessionTwo.loadDigitalAlbum(for: freshSummaryFromServer))
        #expect(loadedBundle.subfolderURL == subfolderURL)
        #expect(loadedBundle.info.albumTitle == "Discovery")
        #expect(loadedBundle.info.artistName == "Daft Punk")
        #expect(loadedBundle.info.hasCompleteSongs == true)
        #expect(loadedBundle.songs?.digitalTracks.first?.title == "One More Time")
        #expect(loadedBundle.frontCoverCG != nil)
        #expect(loadedBundle.discCG != nil)
        #expect(loadedBundle.backdropCG != nil)

        let serviceSessionTwo = CDOnlineArtworkService(archiveStore: storeSessionTwo)
        let mbCached = try #require(serviceSessionTwo.cachedMetadataAndArtwork(for: freshSummaryFromServer))
        #expect(mbCached.albumTitle == "Discovery")
        #expect(mbCached.tracks.first?.title == "One More Time")
        #expect(mbCached.frontCoverImage != nil)
        #expect(mbCached.discImage != nil)
        #expect(mbCached.ambientCoverBackdrop != nil)
    }

    private func makeSolidCGImage(width: Int, height: Int) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.setFillColor(red: 0.25, green: 0.55, blue: 0.85, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    @Test("SMB URL normalization handles smb://, UNC //, and bare host/share formats")
    func testSMBURLNormalization() {
        #expect(LocalMusicLibraryManager.normalizeSMBURL("smb://nas.local/Music")?.absoluteString == "smb://nas.local/Music")
        #expect(LocalMusicLibraryManager.normalizeSMBURL("//192.168.1.50/Audio")?.absoluteString == "smb://192.168.1.50/Audio")
        #expect(LocalMusicLibraryManager.normalizeSMBURL("fileserver.local/FLAC")?.absoluteString == "smb://fileserver.local/FLAC")
        #expect(LocalMusicLibraryManager.normalizeSMBURL("http://not-smb.local/share") == nil)
        #expect(LocalMusicLibraryManager.normalizeSMBURL("   ") == nil)
    }

    @Test("LocalMusicLibraryManager imports files and stores SMB/local albums permanently on computer")
    @MainActor
    func testStoreFilesAndAlbumsOnComputerStorage() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("iDigiPlayer_ComputerStoreTest_\(UUID().uuidString)", isDirectory: true)
        let sourceShareDir = tempRoot.appendingPathComponent("SimulatedSMB/Daft Punk/Homework", isDirectory: true)
        let managedStorageDir = tempRoot.appendingPathComponent("ManagedMacMusic", isDirectory: true)
        let customCacheURL = tempRoot.appendingPathComponent("index.json")

        try fm.createDirectory(at: sourceShareDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let wavData = makeSyntheticStereoWAV(sampleRate: 44_100, durationSeconds: 0.5)
        let trackURL = sourceShareDir.appendingPathComponent("01 - Da Funk.wav")
        let coverURL = sourceShareDir.appendingPathComponent("cover.jpg")
        try wavData.write(to: trackURL)
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: coverURL)

        let manager = LocalMusicLibraryManager(
            customCacheURL: customCacheURL,
            customManagedStorageURL: managedStorageDir
        )

        let smbTrack = DigitalTrack(
            id: "smb-1",
            title: "Da Funk",
            artist: "Daft Punk",
            album: "Homework",
            albumID: "alb-hw",
            trackNumber: 1,
            discNumber: 1,
            duration: 0.5,
            sampleRate: 44_100,
            bitDepth: 16,
            fileExtension: "wav",
            localFileURL: trackURL,
            localArtworkURL: coverURL,
            source: .local
        )
        let smbAlbum = DigitalAlbum(
            id: "alb-hw",
            title: "Homework",
            artist: "Daft Punk",
            trackCount: 1,
            duration: 0.5,
            localArtworkURL: coverURL,
            source: .local,
            tracks: [smbTrack]
        )

        let storedDir = try #require(await manager.storeLocalOrSMBAlbumOnComputer(smbAlbum))
        #expect(storedDir.path.hasPrefix(managedStorageDir.path))
        #expect(fm.fileExists(atPath: storedDir.appendingPathComponent("01 - Da Funk.wav").path))
        #expect(fm.fileExists(atPath: storedDir.appendingPathComponent("cover.jpg").path))
        #expect(manager.watchedFolderURLs.contains(managedStorageDir.standardizedFileURL))

        // Wait briefly for detached rescan to index stored file
        for _ in 0..<60 where manager.isScanning {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let expectedFile = storedDir.appendingPathComponent("01 - Da Funk.wav").resolvingSymlinksInPath().path
        #expect(manager.tracks.contains { $0.localFileURL?.resolvingSymlinksInPath().path == expectedFile })
        #expect(manager.isAlbumStoredOnComputer(title: "Homework", artist: "Daft Punk") == true)
    }

    @Test("CDOnlineArtworkService extracts Album vs Single release summaries and prefers full Album covers")
    func testCoverCandidateSummaryParsingAndRanking() {
        let singleRelease: [String: Any] = [
            "id": "rel-single",
            "title": "One More Time",
            "date": "2000-11-30",
            "country": "FR",
            "status": "Official",
            "artist-credit": [["name": "Daft Punk", "joinphrase": ""]],
            "release-group": ["id": "rg-single", "primary-type": "Single", "secondary-types": []],
            "media": [["format": "12\" Vinyl", "track-count": 2]],
            "cover-art-archive": ["front": true, "count": 2]
        ]
        let fullAlbumRelease: [String: Any] = [
            "id": "rel-album",
            "title": "Discovery",
            "date": "2001-03-13",
            "country": "JP",
            "status": "Official",
            "artist-credit": [["name": "Daft Punk", "joinphrase": ""]],
            "release-group": ["id": "rg-album", "primary-type": "Album", "secondary-types": []],
            "media": [["format": "CD", "track-count": 14]],
            "cover-art-archive": ["front": true, "count": 5]
        ]

        let summaries = CDOnlineArtworkService.parseCoverCandidateReleaseSummaries(
            [singleRelease, fullAlbumRelease],
            targetAlbum: "Discovery",
            targetArtist: "Daft Punk",
            expectedTrackCount: 14
        )
        #expect(summaries.count == 2)
        #expect(summaries.first?.id == "rel-album")
        #expect(summaries.first?.releaseType == "Album")
        #expect(summaries.first?.mediaFormat == "CD")
        #expect(summaries.first?.country == "JP")
        #expect(summaries.first?.trackCount == 14)

        let second = summaries.last
        #expect(second?.id == "rel-single")
        #expect(second?.releaseType == "Single")
        #expect(second?.mediaFormat == "12\" Vinyl")
    }

    @MainActor
    @Test("MetadataArchiveStore replaces stale disc image when clearExistingDiscIfNil is true and LocalMusicLibraryManager applies custom cover overrides")
    func testManualCoverOverrideAndArchiveReplacement() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("iDigiCoverOverrideTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let archive = MetadataArchiveStore(
            rootDirectory: tempRoot.appendingPathComponent("Archive", isDirectory: true),
            legacyCacheDirectory: tempRoot.appendingPathComponent("Legacy", isDirectory: true)
        )

        let album = DigitalAlbum(
            id: "local-alb-1",
            title: "Random Access Memories",
            artist: "Daft Punk",
            trackCount: 13,
            duration: 4400,
            source: .local,
            tracks: []
        )

        let dummyColorSpace = CGColorSpaceCreateDeviceRGB()
        func makeSolidCG(r: UInt8) -> CGImage? {
            let ctx = CGContext(
                data: nil,
                width: 8,
                height: 8,
                bitsPerComponent: 8,
                bytesPerRow: 32,
                space: dummyColorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            ctx?.setFillColor(red: CGFloat(r) / 255.0, green: 0.4, blue: 0.6, alpha: 1.0)
            ctx?.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            return ctx?.makeImage()
        }

        let initialCover = try #require(makeSolidCG(r: 200))
        let staleDisc = try #require(makeSolidCG(r: 120))
        let newCover = try #require(makeSolidCG(r: 40))

        _ = archive.saveDigitalAlbum(
            album,
            resolvedTracks: [],
            releaseID: "old-rel",
            releaseGroupID: nil,
            candidateReleaseIDs: nil,
            coverLookupDone: true,
            frontCoverCG: initialCover,
            discCG: staleDisc,
            backdropCG: initialCover
        )
        #expect(archive.loadDigitalAlbum(for: album)?.discCG != nil)

        // Replace with a cover-only release and clear stale disc image
        _ = archive.saveDigitalAlbum(
            album,
            resolvedTracks: [],
            releaseID: "new-rel",
            releaseGroupID: nil,
            candidateReleaseIDs: nil,
            coverLookupDone: true,
            frontCoverCG: newCover,
            discCG: nil,
            backdropCG: newCover,
            clearExistingDiscIfNil: true
        )

        let reloaded = try #require(archive.loadDigitalAlbum(for: album))
        #expect(reloaded.info.musicBrainzReleaseID == "new-rel")
        #expect(reloaded.frontCoverCG != nil)
        #expect(reloaded.discCG == nil)

        let manager = LocalMusicLibraryManager(
            customCacheURL: tempRoot.appendingPathComponent("local_idx.json"),
            customManagedStorageURL: tempRoot.appendingPathComponent("Managed", isDirectory: true)
        )
        let frontNS = NSImage(cgImage: newCover, size: NSSize(width: 8, height: 8))
        let manualResult = DigitalAlbumMusicBrainzResult(
            albumTitle: "Random Access Memories (Deluxe)",
            artistName: "Daft Punk",
            year: 2013,
            genre: "Electronic",
            tracks: [],
            releaseID: "new-rel",
            releaseGroupID: nil,
            frontCoverImage: frontNS,
            discImage: nil,
            ambientCoverBackdrop: frontNS
        )
        let applied = manager.applyCustomMusicBrainzResult(manualResult, onto: album, updateMetadata: true)
        #expect(applied.title == "Random Access Memories (Deluxe)")
        #expect(manager.customFrontCovers[album.id] != nil)
        #expect(manager.customBackdrops[album.id] != nil)
        #expect(manager.customDiscImages[album.id] == nil)
    }

    @Test("Metadata-only restoration survives absent artwork and songs; thumbnails stay bounded")
    func testLightweightArchiveRestoration() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MetadataArchiveStore(rootDirectory: root)
        let album = DigitalAlbum(id: "lazy", title: "Album", artist: "Artist", trackCount: 1,
                                 duration: 60, source: .navidrome(serverID: UUID()), tracks: [])
        let cover = try #require(makeSolidCGImage(width: 1600, height: 800))
        let folder = try #require(store.saveDigitalAlbum(album, resolvedTracks: [], releaseID: "release",
            releaseGroupID: nil, candidateReleaseIDs: nil, coverLookupDone: true,
            frontCoverCG: cover, discCG: cover, backdropCG: cover))
        let thumbnail = try #require(store.loadDigitalAlbumThumbnail(for: album, size: 2048))
        #expect(thumbnail.width == 256)
        #expect(thumbnail.height == 128)
        let front = try #require(store.loadDigitalAlbumFrontCover(for: album, maxPixelSize: 300))
        #expect(front.width == 300)
        #expect(front.height == 150)
        let pngData = try Data(contentsOf: folder.appendingPathComponent("cover.png"))
        let decoded = try #require(MetadataArchiveStore.loadThumbnail(from: pngData, maxPixelSize: 300))
        #expect(decoded.width == 300)
        for filename in ["songs.json", "cover.png", "disc.png", "backdrop.png"] {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(filename))
        }
        let info = try #require(store.loadDigitalAlbumMetadataOnly(for: album))
        #expect(info.albumTitle == "Album")
        #expect(info.musicBrainzReleaseID == "release")
        #expect(info.coverLookupDone)
        #expect(store.hydrateMetadataOnly(album).tracks.isEmpty)
    }

    @Test("Artwork overrides keep thumbnail and detail caches bounded")
    @MainActor
    func testArtworkCacheBounds() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalMusicLibraryManager(customCacheURL: root.appendingPathComponent("index.json"),
                                            customManagedStorageURL: root.appendingPathComponent("Music"))
        let navidrome = NavidromeServerManager()
        let cg = try #require(makeSolidCGImage(width: 512, height: 384))
        let image = NSImage(cgImage: cg, size: NSSize(width: 512, height: 384))
        let result = DigitalAlbumMusicBrainzResult(albumTitle: nil, artistName: nil, year: nil, genre: nil,
            tracks: [], releaseID: nil, releaseGroupID: nil, frontCoverImage: image,
            discImage: image, ambientCoverBackdrop: image)
        for index in 0..<125 {
            let album = DigitalAlbum(id: "bounded-\(index)", title: "Album", artist: "Artist",
                                     trackCount: 0, duration: 0, source: .local, tracks: [])
            local.applyCustomMusicBrainzResult(result, onto: album)
            navidrome.selectedAlbum = album
            navidrome.applyManualMusicBrainzResult(result, onto: album, updateMetadata: false)
            #expect(local.customFrontCovers.count <= 120)
            #expect(local.customDiscImages.count <= 4)
            #expect(local.customBackdrops.count <= 4)
            #expect(navidrome.albumFrontCovers.count <= 120)
            #expect(navidrome.albumDiscImages.count <= 4)
            #expect(navidrome.albumBackdrops.count <= 4)
        }
        for image in Array(local.customFrontCovers.values) + Array(navidrome.albumFrontCovers.values) {
            let thumbnail = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            #expect(max(thumbnail.width, thumbnail.height) <= 256)
        }
    }

    @Test("Digital playback keeps CD RAM by default and releases it only when disabled")
    @MainActor
    func testCDRAMRetentionPreference() async throws {
        let defaults = UserDefaults.standard
        let key = OpticalEngineDefaults.keepCDInRAMDuringDigitalKey
        let savedPreference = defaults.object(forKey: key)
        let savedMode = defaults.object(forKey: OpticalEngineDefaults.engineModeKey)
        defaults.removeObject(forKey: key)
        defaults.set(OpticalEngineMode.hiFi.rawValue, forKey: OpticalEngineDefaults.engineModeKey)
        let controller = AudioPlaybackController()
        defaults.set(savedMode, forKey: OpticalEngineDefaults.engineModeKey)
        defer {
            controller.purgeCacheForEject()
            defaults.set(savedPreference, forKey: key)
        }
        #expect(controller.keepCDInRAMDuringDigital)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("1 Track.wav")
        try makeSyntheticStereoWAV(sampleRate: 44_100, durationSeconds: 0.5).write(to: url)
        let track = AudioCDTrack(trackNumber: 1, title: "Track", fileURL: url, duration: 0.5)
        controller.setTracks([track])
        for _ in 0..<100 where controller.ramCacheProgress < 1 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let cachedBytes = controller.ramBytesAllocated
        #expect(cachedBytes > 0)
        controller.releasePinnedRAMCacheIfIdle()
        #expect(controller.ramBytesAllocated == cachedBytes)
        controller.keepCDInRAMDuringDigital = false
        #expect(defaults.object(forKey: key) as? Bool == false)
        controller.releasePinnedRAMCacheIfIdle()
        #expect(controller.ramBytesAllocated == 0)
    }

    @Test("Playback client retains independent credentials and configuration")
    func testDedicatedPlaybackClient() async throws {
        let config = NavidromeServerConfig(id: UUID(), name: "Test", baseURL: URL(string: "https://music.example.com")!, username: "listener")
        let catalog = NavidromeClient(config: config, passwordOverride: "original")
        let playback = await catalog.makePlaybackClient()
        #expect(catalog !== playback)
        await catalog.updateConfig(config, passwordOverride: "replacement")
        let url = try await playback.buildEndpointURL(endpoint: "stream", customSalt: "fixed")
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.first(where: { $0.name == "t" })?.value == SubsonicAuthTokenGenerator.makeToken(password: "original", customSalt: "fixed").token)
    }

    @Test("PlaylistManager creates, deduplicates, reorders, deletes, and persists playlists")
    @MainActor
    func testPlaylistManagerCRUDAndPersistence() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("playlists.json")

        let track1 = DigitalTrack(id: "pl-1", title: "One", artist: "A", album: "Alb", albumID: "alb1", duration: 120, fileExtension: "flac", source: .local)
        let track2 = DigitalTrack(id: "pl-2", title: "Two", artist: "A", album: "Alb", albumID: "alb1", duration: 180, fileExtension: "flac", source: .local)
        let track3 = DigitalTrack(
            id: "pl-3",
            title: "Three",
            artist: "B",
            album: "Alb2",
            albumID: "alb2",
            duration: 90,
            fileExtension: "flac",
            source: .navidrome(serverID: UUID())
        )

        let manager = PlaylistManager(storageURL: fileURL)
        #expect(manager.playlists.isEmpty)

        let created = manager.createPlaylist(name: "Road Trip", initialTracks: [track1])
        #expect(manager.playlists.count == 1)
        #expect(created.name == "Road Trip")
        #expect(created.tracks == [track1])

        // Adding tracks deduplicates already-present track IDs while appending new ones
        manager.addTracks([track1, track2, track3], toPlaylistID: created.id)
        #expect(manager.playlist(withID: created.id)?.tracks.map(\.id) == ["pl-1", "pl-2", "pl-3"])

        manager.renamePlaylist(id: created.id, to: "Night Drive")
        #expect(manager.playlist(withID: created.id)?.name == "Night Drive")

        manager.moveTracks(from: IndexSet(integer: 2), to: 0, inPlaylistID: created.id)
        #expect(manager.playlist(withID: created.id)?.tracks.map(\.id) == ["pl-3", "pl-1", "pl-2"])

        manager.removeTrack(at: 1, fromPlaylistID: created.id)
        #expect(manager.playlist(withID: created.id)?.tracks.map(\.id) == ["pl-3", "pl-2"])
        #expect(manager.playlist(withID: created.id)?.totalDuration == 270)

        // Allow async JSON writer to flush, then reload in a fresh manager
        for _ in 0..<40 where !FileManager.default.fileExists(atPath: fileURL.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(60))

        let reloaded = PlaylistManager(storageURL: fileURL)
        #expect(reloaded.playlists.count == 1)
        #expect(reloaded.playlists.first?.name == "Night Drive")
        #expect(reloaded.playlists.first?.tracks.map(\.id) == ["pl-3", "pl-2"])

        manager.deletePlaylist(id: created.id)
        #expect(manager.playlists.isEmpty)
    }

    @Test("currentTimePublisher emits playhead updates without firing objectWillChange on 10 Hz ticks, and O(1) album lookup / backdrop clearing stay consistent")
    @MainActor
    func testDecoupledPlayheadPublisherAndIndexedAlbumLookups() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let indexURL = dir.appendingPathComponent("library-index.json")
        let storageDir = dir.appendingPathComponent("ManagedMusic", isDirectory: true)
        let local = LocalMusicLibraryManager(customCacheURL: indexURL, customManagedStorageURL: storageDir)

        let storedWAV = dir.appendingPathComponent("Source/Artist/Album/01 Song.wav")
        try FileManager.default.createDirectory(at: storedWAV.deletingLastPathComponent(), withIntermediateDirectories: true)
        try makeSyntheticStereoWAV(sampleRate: 44_100, durationSeconds: 0.6, sineFrequency: 440.0, amplitude: 0.3).write(to: storedWAV)

        let sourceTrack = DigitalTrack(
            id: "idx-src-1",
            title: "Song",
            artist: "Indexed Artist",
            album: "Indexed Album",
            albumID: "idx-alb-1",
            trackNumber: 1,
            discNumber: 1,
            duration: 0.6,
            sampleRate: 44_100,
            bitDepth: 16,
            fileExtension: "wav",
            localFileURL: storedWAV,
            source: .local
        )
        let sourceAlbum = DigitalAlbum(
            id: "idx-alb-1",
            title: "Indexed Album",
            artist: "Indexed Artist",
            trackCount: 1,
            duration: 0.6,
            source: .local,
            tracks: [sourceTrack]
        )
        _ = try #require(await local.storeLocalOrSMBAlbumOnComputer(sourceAlbum))
        for _ in 0..<60 where local.isScanning {
            try await Task.sleep(for: .milliseconds(25))
        }
        let importedAlbum = try #require(local.albums.first)
        #expect(local.album(withID: importedAlbum.id)?.title == "Indexed Album")
        #expect(local.isAlbumStoredOnComputer(title: "Indexed Album", artist: "Indexed Artist"))
        #expect(!local.isAlbumStoredOnComputer(title: "Missing Album", artist: "Indexed Artist"))

        let cg = try #require(makeSolidCGImage(width: 96, height: 96))
        let initialCover = NSImage(cgImage: cg, size: NSSize(width: 96, height: 96))
        let initialBackdrop = NSImage(cgImage: cg, size: NSSize(width: 96, height: 96))
        let resultWithBackdrop = DigitalAlbumMusicBrainzResult(
            albumTitle: "Indexed Album",
            artistName: "Indexed Artist",
            year: 2026,
            genre: nil,
            tracks: [],
            releaseID: "mb-bd-1",
            releaseGroupID: "rg-bd-1",
            frontCoverImage: initialCover,
            discImage: nil,
            ambientCoverBackdrop: initialBackdrop
        )
        local.applyCustomMusicBrainzResult(resultWithBackdrop, onto: importedAlbum)
        #expect(local.customBackdrops[importedAlbum.id] != nil)

        let resultWithoutBackdrop = DigitalAlbumMusicBrainzResult(
            albumTitle: "Indexed Album",
            artistName: "Indexed Artist",
            year: 2026,
            genre: nil,
            tracks: [],
            releaseID: "mb-bd-2",
            releaseGroupID: "rg-bd-1",
            frontCoverImage: initialCover,
            discImage: nil,
            ambientCoverBackdrop: nil
        )
        local.applyCustomMusicBrainzResult(resultWithoutBackdrop, onto: importedAlbum)
        #expect(local.customBackdrops[importedAlbum.id] == nil)

        // Verify DigitalAudioPlayerEngine.currentTimePublisher emits progress ticks without firing objectWillChange
        let engine = DigitalAudioPlayerEngine()
        engine.volume = 0.0
        defer { engine.stop() }

        let track = DigitalTrack(
            id: "pub-test-1",
            title: "Song",
            artist: "Indexed Artist",
            album: "Indexed Album",
            albumID: importedAlbum.id,
            duration: 0.6,
            sampleRate: 44_100,
            bitDepth: 16,
            fileExtension: "wav",
            localFileURL: storedWAV,
            source: .local
        )

        var publishedTimes: [TimeInterval] = []
        let timeCancellable = engine.currentTimePublisher.sink { t in
            publishedTimes.append(t)
        }
        defer { timeCancellable.cancel() }

        engine.loadQueue([track], startAt: 0, autoPlay: true)
        for _ in 0..<40 where engine.playbackState != .playing || engine.isBuffering {
            try await Task.sleep(for: .milliseconds(15))
        }

        var objectWillChangeCountDuringSteadyPlay = 0
        let owcCancellable = engine.objectWillChange.sink { _ in
            objectWillChangeCountDuringSteadyPlay += 1
        }
        defer { owcCancellable.cancel() }

        try await Task.sleep(for: .milliseconds(260))
        #expect(publishedTimes.contains { $0 > 0.05 })
        #expect(objectWillChangeCountDuringSteadyPlay == 0)

        // Verify DigitalAudioTransport queue runs strictly at QOS_CLASS_DEFAULT even when invoked from @MainActor / .userInitiated
        let mainActorDispatchedQoS = await engine.transportQueueQoSForTesting()
        #expect(mainActorDispatchedQoS == QOS_CLASS_DEFAULT)
        let userInitiatedDispatchedQoS = await Task(priority: .userInitiated) {
            await engine.transportQueueQoSForTesting()
        }.value
        #expect(userInitiatedDispatchedQoS == QOS_CLASS_DEFAULT)

        // Verify volume and balance adjustments emit on volumeLevelsPublisher without firing objectWillChange
        var volumeOwcCount = 0
        let volumeOwc = engine.objectWillChange.sink { _ in volumeOwcCount += 1 }
        defer { volumeOwc.cancel() }

        var observedVolumes: [Float] = []
        let volCancellable = engine.volumeLevelsPublisher.sink { observedVolumes.append($0.volume) }
        defer { volCancellable.cancel() }

        engine.volume = 0.5
        engine.volume = 0.75
        engine.balance = -0.25
        #expect(volumeOwcCount == 0)
        #expect(observedVolumes.contains { abs($0 - 0.75) < 0.001 })
    }

    @Test("CoreAudioSampleRateController picks exact, multiple, and divisor DAC rates cleanly")
    func testCoreAudioSampleRateSelection() {
        let hiResDAC: [AudioValueRange] = [
            AudioValueRange(mMinimum: 44_100, mMaximum: 44_100),
            AudioValueRange(mMinimum: 48_000, mMaximum: 48_000),
            AudioValueRange(mMinimum: 88_200, mMaximum: 88_200),
            AudioValueRange(mMinimum: 96_000, mMaximum: 96_000),
            AudioValueRange(mMinimum: 176_400, mMaximum: 176_400),
            AudioValueRange(mMinimum: 192_000, mMaximum: 192_000)
        ]
        #expect(CoreAudioSampleRateController.bestSupportedSampleRate(for: 192_000, supportedRanges: hiResDAC) == 192_000)
        #expect(CoreAudioSampleRateController.bestSupportedSampleRate(for: 44_100, supportedRanges: hiResDAC) == 44_100)
        #expect(CoreAudioSampleRateController.bestSupportedSampleRate(for: 96_000, supportedRanges: hiResDAC) == 96_000)

        let cap96DAC: [AudioValueRange] = [
            AudioValueRange(mMinimum: 44_100, mMaximum: 44_100),
            AudioValueRange(mMinimum: 48_000, mMaximum: 48_000),
            AudioValueRange(mMinimum: 88_200, mMaximum: 88_200),
            AudioValueRange(mMinimum: 96_000, mMaximum: 96_000)
        ]
        #expect(CoreAudioSampleRateController.bestSupportedSampleRate(for: 192_000, supportedRanges: cap96DAC) == 96_000)

        let upsampleOnlyDAC: [AudioValueRange] = [
            AudioValueRange(mMinimum: 88_200, mMaximum: 88_200),
            AudioValueRange(mMinimum: 96_000, mMaximum: 96_000),
            AudioValueRange(mMinimum: 176_400, mMaximum: 176_400)
        ]
        #expect(CoreAudioSampleRateController.bestSupportedSampleRate(for: 44_100, supportedRanges: upsampleOnlyDAC) == 88_200)

        let continuousDAC: [AudioValueRange] = [
            AudioValueRange(mMinimum: 44_100, mMaximum: 384_000)
        ]
        #expect(CoreAudioSampleRateController.bestSupportedSampleRate(for: 192_000, supportedRanges: continuousDAC) == 192_000)
        #expect(CoreAudioSampleRateController.bestSupportedSampleRate(for: 0, supportedRanges: hiResDAC) == nil)
        #expect(CoreAudioSampleRateController.bestSupportedSampleRate(for: 192_000, supportedRanges: []) == nil)
    }

    @Test("Reverting a Navidrome album restores original server metadata and cover art and persists across reloads")
    @MainActor
    func testRevertToOriginalNavidromeDataRestoresAndPersists() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RevertNavidrome_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MetadataArchiveStore(rootDirectory: root)
        let artworkService = CDOnlineArtworkService(archiveStore: store)
        let serverID = UUID()
        let config = NavidromeServerConfig(
            id: serverID,
            name: "Mock Navidrome",
            baseURL: URL(string: "https://mock-navidrome.local")!,
            username: "listener"
        )
        store.registerServerConfig(config)

        let origCG = try #require(makeSolidCGImage(width: 120, height: 120, red: 220, green: 40, blue: 40))
        let origRep = NSBitmapImageRep(cgImage: origCG)
        let origPNG = try #require(origRep.representation(using: .png, properties: [:]))

        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.protocolClasses = [MockNavidromeURLProtocol.self]
        MockNavidromeURLProtocol.handler = { request in
            let url = try #require(request.url)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path.hasSuffix("/rest/getAlbum.view") {
                let json: [String: Any] = [
                    "subsonic-response": [
                        "status": "ok",
                        "version": "1.16.1",
                        "album": [
                            "id": "nav-alb-rev-1",
                            "name": "Original Navidrome Album",
                            "artist": "Original Navidrome Artist",
                            "year": 1998,
                            "genre": "Ambient",
                            "songCount": 1,
                            "duration": 210,
                            "coverArt": "al-orig-1",
                            "song": [
                                [
                                    "id": "nav-trk-1",
                                    "title": "01_raw_navidrome_title",
                                    "artist": "Original Navidrome Artist",
                                    "album": "Original Navidrome Album",
                                    "albumId": "nav-alb-rev-1",
                                    "track": 1,
                                    "discNumber": 1,
                                    "year": 1998,
                                    "genre": "Ambient",
                                    "duration": 210,
                                    "bitDepth": 16,
                                    "samplingRate": 44100,
                                    "suffix": "flac",
                                    "coverArt": "al-orig-1"
                                ]
                            ]
                        ]
                    ]
                ]
                return (response, try JSONSerialization.data(withJSONObject: json))
            } else if url.path.hasSuffix("/rest/getCoverArt.view") {
                return (response, origPNG)
            }
            throw URLError(.fileDoesNotExist)
        }
        defer { MockNavidromeURLProtocol.handler = nil }

        let session = URLSession(configuration: urlConfig)
        let client = NavidromeClient(config: config, passwordOverride: "pass", session: session)
        let manager = NavidromeServerManager(
            archiveStore: store,
            artworkService: artworkService,
            loadSavedConfiguration: false
        )

        let mbTrack = DigitalTrack(
            id: "nav-trk-1",
            title: "MusicBrainz Track Title",
            artist: "MusicBrainz Artist",
            album: "MusicBrainz Album Title",
            albumID: "nav-alb-rev-1",
            trackNumber: 1,
            discNumber: 1,
            year: 2020,
            genre: "Electronic",
            duration: 210,
            sampleRate: 44_100,
            bitDepth: 16,
            fileExtension: "flac",
            coverArtID: "al-orig-1",
            musicBrainzID: "mb-rec-1",
            source: .navidrome(serverID: serverID)
        )
        let mbAlbum = DigitalAlbum(
            id: "nav-alb-rev-1",
            title: "MusicBrainz Album Title",
            artist: "MusicBrainz Artist",
            year: 2020,
            genre: "Electronic",
            trackCount: 1,
            duration: 210,
            coverArtID: "al-orig-1",
            musicBrainzID: "mb-rel-1",
            source: .navidrome(serverID: serverID),
            tracks: [mbTrack]
        )

        let mbFrontCG = try #require(makeSolidCGImage(width: 120, height: 120, red: 30, green: 60, blue: 220))
        let mbDiscCG = try #require(makeSolidCGImage(width: 120, height: 120, red: 30, green: 200, blue: 60))
        let mbFrontNS = NSImage(cgImage: mbFrontCG, size: NSSize(width: 120, height: 120))
        let mbDiscNS = NSImage(cgImage: mbDiscCG, size: NSSize(width: 120, height: 120))

        store.saveDigitalAlbum(
            mbAlbum,
            resolvedTracks: [
                MBResolvedTrackMetadata(discNumber: 1, trackNumber: 1, title: "MusicBrainz Track Title", artist: "MusicBrainz Artist", recordingID: "mb-rec-1")
            ],
            releaseID: "mb-rel-1",
            releaseGroupID: "mb-rg-1",
            candidateReleaseIDs: ["mb-rel-1"],
            coverLookupDone: true,
            frontCoverCG: mbFrontCG,
            discCG: mbDiscCG,
            backdropCG: mbFrontCG
        )

        var mbSummary = mbAlbum
        mbSummary.tracks = []
        manager.configureForTesting(config: config, client: client, albums: [mbSummary])
        manager.selectedAlbum = mbAlbum
        let mbResult = DigitalAlbumMusicBrainzResult(
            albumTitle: mbAlbum.title,
            artistName: mbAlbum.artist,
            year: mbAlbum.year,
            genre: mbAlbum.genre,
            tracks: [],
            releaseID: "mb-rel-1",
            releaseGroupID: "mb-rg-1",
            frontCoverImage: mbFrontNS,
            discImage: mbDiscNS,
            ambientCoverBackdrop: mbFrontNS
        )
        manager.applyManualMusicBrainzResult(mbResult, onto: mbAlbum, updateMetadata: true)

        var lastEngineAlbum: DigitalAlbum?
        manager.onAlbumEnriched = { lastEngineAlbum = $0 }

        #expect(manager.albumDiscImages[mbAlbum.id] != nil)
        #expect(manager.selectedAlbum?.title == "MusicBrainz Album Title")

        let reverted = try await manager.revertToOriginalNavidromeData(for: mbAlbum)

        #expect(reverted.title == "Original Navidrome Album")
        #expect(reverted.artist == "Original Navidrome Artist")
        #expect(reverted.year == 1998)
        #expect(reverted.genre == "Ambient")
        #expect(reverted.tracks.count == 1)
        #expect(reverted.tracks.first?.title == "01_raw_navidrome_title")
        #expect(manager.albums.first?.title == "Original Navidrome Album")
        #expect(manager.selectedAlbum?.title == "Original Navidrome Album")
        #expect(manager.selectedAlbum?.tracks.first?.title == "01_raw_navidrome_title")
        #expect(lastEngineAlbum?.tracks.first?.title == "01_raw_navidrome_title")
        #expect(manager.albumDiscImages[mbAlbum.id] == nil)
        #expect(manager.albumFrontCovers[mbAlbum.id] != nil)
        #expect(manager.albumBackdrops[mbAlbum.id] != nil)

        // Verify disk archive persists the original Navidrome state and opt-out flag
        let bundle = try #require(store.loadDigitalAlbum(for: reverted))
        #expect(bundle.info.useOriginalSourceMetadata == true)
        #expect(bundle.info.albumTitle == "Original Navidrome Album")
        #expect(bundle.songs?.resolvedTracks.isEmpty == true)
        #expect(bundle.discCG == nil)
        #expect(bundle.frontCoverCG != nil)

        // Verify refreshCatalog / hydrateMetadataOnly keeps fresh Navidrome server summary instead of old MB metadata
        let freshSummary = DigitalAlbum(
            id: "nav-alb-rev-1",
            title: "Updated Server Album Title",
            artist: "Original Navidrome Artist",
            trackCount: 1,
            duration: 210,
            coverArtID: "al-orig-1",
            source: .navidrome(serverID: serverID),
            tracks: []
        )
        #expect(store.hydrateMetadataOnly(freshSummary).title == "Updated Server Album Title")

        // Verify online artwork service honors opt-out without touching MusicBrainz
        let resolvedAfterRevert = await artworkService.resolveMetadataAndArtwork(for: reverted)
        #expect(resolvedAfterRevert.albumTitle == "Original Navidrome Album")
        #expect(resolvedAfterRevert.discImage == nil)

        // Verify reloading album details stays on original Navidrome data
        await manager.loadAlbumDetails(mbSummary)
        #expect(manager.selectedAlbum?.title == "Original Navidrome Album")
        #expect(manager.albumDiscImages[mbAlbum.id] == nil)

        // Verify reverting an album whose Navidrome server has no coverArt removes stale covers/thumbnails
        let noCoverAlbum = DigitalAlbum(
            id: "nav-alb-nocover",
            title: "MB Overridden No Cover",
            artist: "MB Artist",
            trackCount: 1,
            duration: 120,
            coverArtID: nil,
            source: .navidrome(serverID: serverID),
            tracks: []
        )
        store.saveDigitalAlbum(
            noCoverAlbum,
            resolvedTracks: [],
            releaseID: "mb-nc-1",
            releaseGroupID: nil,
            candidateReleaseIDs: nil,
            coverLookupDone: true,
            frontCoverCG: mbFrontCG,
            discCG: mbDiscCG,
            backdropCG: mbFrontCG
        )
        let staleThumbKey = manager.thumbnailCacheKey(albumID: noCoverAlbum.id, coverArtID: nil)
        ThumbnailImageCache.shared.store(mbFrontNS, for: staleThumbKey)
        manager.configureForTesting(config: config, client: client, albums: [noCoverAlbum])
        manager.selectedAlbum = noCoverAlbum
        manager.applyManualMusicBrainzResult(mbResult, onto: noCoverAlbum, updateMetadata: true)

        MockNavidromeURLProtocol.handler = { request in
            let url = try #require(request.url)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json: [String: Any] = [
                "subsonic-response": [
                    "status": "ok",
                    "version": "1.16.1",
                    "album": [
                        "id": "nav-alb-nocover",
                        "name": "Navidrome Without Cover",
                        "artist": "Navidrome Artist",
                        "songCount": 1,
                        "duration": 120,
                        "song": [
                            [
                                "id": "nc-1",
                                "title": "Track One",
                                "artist": "Navidrome Artist",
                                "album": "Navidrome Without Cover",
                                "albumId": "nav-alb-nocover",
                                "track": 1,
                                "discNumber": 1,
                                "duration": 120,
                                "suffix": "flac"
                            ]
                        ]
                    ]
                ]
            ]
            return (response, try JSONSerialization.data(withJSONObject: json))
        }

        let revertedNoCover = try await manager.revertToOriginalNavidromeData(for: noCoverAlbum)
        #expect(revertedNoCover.title == "Navidrome Without Cover")
        #expect(manager.albumFrontCovers[noCoverAlbum.id] == nil)
        #expect(manager.albumDiscImages[noCoverAlbum.id] == nil)
        #expect(manager.albumBackdrops[noCoverAlbum.id] == nil)
        #expect(ThumbnailImageCache.shared.image(for: staleThumbKey) == nil)
        let noCoverBundle = try #require(store.loadDigitalAlbum(for: revertedNoCover))
        #expect(noCoverBundle.frontCoverCG == nil)
        #expect(noCoverBundle.discCG == nil)
        #expect(noCoverBundle.backdropCG == nil)
        #expect(noCoverBundle.info.useOriginalSourceMetadata == true)
    }

    private func makeSolidCGImage(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.setFillColor(red: CGFloat(red) / 255.0, green: CGFloat(green) / 255.0, blue: CGFloat(blue) / 255.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    // MARK: - Synthetic PCM WAV Builder

    private func makeSyntheticStereoWAV(
        sampleRate: UInt32,
        durationSeconds: Double,
        sineFrequency: Double = 0,
        amplitude: Double = 0.5
    ) -> Data {
        let channels: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        let frameCount = Int((Double(sampleRate) * durationSeconds).rounded())
        let dataByteCount = UInt32(frameCount * Int(channels) * Int(bitsPerSample / 8))
        let riffSize = UInt32(36) + dataByteCount
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        appendLE(riffSize, to: &data)
        data.append(contentsOf: "WAVE".utf8)

        data.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16), to: &data)
        appendLE(UInt16(1), to: &data) // PCM
        appendLE(channels, to: &data)
        appendLE(sampleRate, to: &data)
        appendLE(byteRate, to: &data)
        appendLE(blockAlign, to: &data)
        appendLE(bitsPerSample, to: &data)

        data.append(contentsOf: "data".utf8)
        appendLE(dataByteCount, to: &data)
        if sineFrequency > 0 {
            let sr = Double(sampleRate)
            for f in 0..<frameCount {
                let sampleVal = sin(2.0 * .pi * sineFrequency * Double(f) / sr) * amplitude
                let intSample = Int16(max(-1.0, min(1.0, sampleVal)) * Double(Int16.max))
                appendLE(intSample, to: &data)
                appendLE(intSample, to: &data)
            }
        } else {
            data.append(Data(count: Int(dataByteCount)))
        }
        return data
    }

    private func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { bytes in
            data.append(contentsOf: bytes)
        }
    }
}

private final class MockNavidromeURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("Navidrome Rating, Offline Downloads & Play Stats Tests", .serialized)
struct NavidromeRatingOfflineStatsTests {

    @Test("Legacy DigitalTrack and DigitalAlbum JSON decode safely with default rating and play stats")
    func legacyCodableDecodingDefaultsStats() throws {
        let legacyTrackJSON = """
        {
          "id": "t-legacy",
          "title": "Old Track",
          "artist": "Old Artist",
          "album": "Old Album",
          "albumArtist": "Old Artist",
          "albumID": "a-legacy",
          "trackNumber": 1,
          "discNumber": 1,
          "duration": 180.0,
          "channelCount": 2,
          "fileExtension": "flac",
          "source": { "local": {} }
        }
        """.data(using: .utf8)!

        let decodedTrack = try JSONDecoder().decode(DigitalTrack.self, from: legacyTrackJSON)
        #expect(decodedTrack.userRating == 0)
        #expect(decodedTrack.playCount == 0)
        #expect(decodedTrack.lastPlayed == nil)
        #expect(decodedTrack.isStarred == false)

        let legacyAlbumJSON = """
        {
          "id": "a-legacy",
          "title": "Old Album",
          "artist": "Old Artist",
          "trackCount": 1,
          "duration": 180.0,
          "source": { "local": {} },
          "tracks": []
        }
        """.data(using: .utf8)!

        let decodedAlbum = try JSONDecoder().decode(DigitalAlbum.self, from: legacyAlbumJSON)
        #expect(decodedAlbum.userRating == 0)
        #expect(decodedAlbum.playCount == 0)
        #expect(decodedAlbum.lastPlayed == nil)
        #expect(decodedAlbum.isStarred == false)
    }

    @Test("NavidromeClient parses play counts, ISO-8601 lastPlayed, userRating, starred, and sends setRating.view")
    func clientParsesStatsAndUpdatesRating() async throws {
        let serverID = UUID()
        let config = NavidromeServerConfig(
            id: serverID,
            name: "Stats Server",
            baseURL: URL(string: "https://navidrome.example.invalid")!,
            username: "listener"
        )
        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.protocolClasses = [MockFeatureURLProtocol.self]
        let session = URLSession(configuration: urlConfig)
        let client = NavidromeClient(config: config, passwordOverride: "secret", session: session)

        let state = MockFeatureState()
        defer { MockFeatureURLProtocol.handler = nil }

        MockFeatureURLProtocol.handler = { @Sendable request in
            let url = try #require(request.url)
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let params = Dictionary(
                (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
                uniquingKeysWith: { _, latest in latest }
            )
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!

            if url.path.hasSuffix("setRating.view") {
                state.withLock { $0.recordedRatings.append((id: params["id"] ?? "", rating: params["rating"] ?? "")) }
                let json: [String: Any] = ["subsonic-response": ["status": "ok", "version": "1.16.1"]]
                return (response, try JSONSerialization.data(withJSONObject: json))
            }

            if url.path.hasSuffix("getAlbum.view") {
                let json: [String: Any] = [
                    "subsonic-response": [
                        "status": "ok",
                        "version": "1.16.1",
                        "album": [
                            "id": "alb-99",
                            "name": "Kid A",
                            "artist": "Radiohead",
                            "songCount": 1,
                            "duration": 250,
                            "userRating": 5,
                            "playCount": 19,
                            "played": "2026-11-15T14:20:00Z",
                            "created": "2026-10-01T08:30:00Z",
                            "starred": "2026-11-10T10:00:00.123Z",
                            "song": [
                                [
                                    "id": "trk-1",
                                    "title": "Everything In Its Right Place",
                                    "artist": "Radiohead",
                                    "album": "Kid A",
                                    "albumId": "alb-99",
                                    "track": 1,
                                    "discNumber": 1,
                                    "duration": 250,
                                    "suffix": "flac",
                                    "userRating": 4,
                                    "playCount": 12,
                                    "played": "2026-11-15T14:20:00.500Z",
                                    "created": "2026-10-01T08:30:05.250Z",
                                    "starred": "2026-11-10T10:00:00Z"
                                ]
                            ]
                        ]
                    ]
                ]
                return (response, try JSONSerialization.data(withJSONObject: json))
            }

            if url.path.hasSuffix("search3.view") {
                let offset = Int(params["songOffset"] ?? "0") ?? 0
                let songs: [[String: Any]] = offset == 0
                    ? [
                        [
                            "id": "trk-1",
                            "title": "Everything In Its Right Place",
                            "artist": "Radiohead",
                            "album": "Kid A",
                            "albumId": "alb-99",
                            "track": 1,
                            "duration": 250,
                            "suffix": "flac",
                            "userRating": 4,
                            "playCount": 12,
                            "played": "2026-11-15T14:20:00Z",
                            "created": "2026-10-01T08:30:05Z"
                        ]
                    ]
                    : []
                let json: [String: Any] = [
                    "subsonic-response": [
                        "status": "ok",
                        "version": "1.16.1",
                        "searchResult3": [
                            "artist": [],
                            "album": [],
                            "song": songs
                        ]
                    ]
                ]
                return (response, try JSONSerialization.data(withJSONObject: json))
            }

            let ok: [String: Any] = ["subsonic-response": ["status": "ok", "version": "1.16.1"]]
            return (response, try JSONSerialization.data(withJSONObject: ok))
        }

        let album = try await client.getAlbum(id: "alb-99", enrichWithMusicBrainz: false)
        #expect(album.userRating == 5)
        #expect(album.playCount == 19)
        #expect(album.lastPlayed != nil)
        #expect(album.addedAt != nil)
        #expect(album.isStarred == true)
        #expect(album.tracks.first?.userRating == 4)
        #expect(album.tracks.first?.playCount == 12)
        #expect(album.tracks.first?.lastPlayed != nil)
        #expect(album.tracks.first?.addedAt != nil)
        #expect(album.tracks.first?.isStarred == true)

        let allSongs = try await client.fetchEntireSongCatalog()
        #expect(allSongs.count == 1)
        #expect(allSongs.first?.playCount == 12)
        #expect(allSongs.first?.userRating == 4)
        #expect(allSongs.first?.addedAt != nil)

        try await client.setRating(id: "trk-1", rating: 5)
        try await client.setRating(id: "trk-1", rating: 0)
        try await client.setRating(id: "trk-1", rating: 9) // Clamps to 5
        let ratings = state.withLock { $0.recordedRatings }
        #expect(ratings.count == 3)
        #expect(ratings[0].id == "trk-1" && ratings[0].rating == "5")
        #expect(ratings[1].id == "trk-1" && ratings[1].rating == "0")
        #expect(ratings[2].id == "trk-1" && ratings[2].rating == "5")
    }

    @Test("OfflineDownloadManager downloads, persists manifest, removes, allows re-download, and feeds playback engine")
    @MainActor
    func offlineDownloadLifecycleAndEngineResolution() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let archiveRoot = root.appendingPathComponent("Archive")
        let downloadsRoot = root.appendingPathComponent("Downloads")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MetadataArchiveStore(rootDirectory: archiveRoot)
        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.protocolClasses = [MockFeatureURLProtocol.self]

        let state = MockFeatureState()
        let samplePayload = Data(repeating: 0xAB, count: 8192)
        defer { MockFeatureURLProtocol.handler = nil }

        MockFeatureURLProtocol.handler = { @Sendable request in
            let url = try #require(request.url)
            state.withLock { $0.streamRequestsCount += 1 }
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "audio/flac"]
            )!
            return (response, samplePayload)
        }

        let serverID = UUID()
        let downloadManager = OfflineDownloadManager(
            storageRootURL: downloadsRoot,
            archiveStore: store,
            sessionConfiguration: urlConfig
        )

        let track = DigitalTrack(
            id: "dl-trk-1",
            title: "Offline Track",
            artist: "Test Artist",
            album: "Test Album",
            albumID: "dl-alb-1",
            trackNumber: 1,
            discNumber: 1,
            duration: 120,
            fileExtension: "flac",
            userRating: 3,
            playCount: 7,
            source: .navidrome(serverID: serverID)
        )
        let streamURL = URL(string: "https://navidrome.example.invalid/rest/stream.view?id=dl-trk-1")!
        downloadManager.downloadTrack(
            track,
            albumTitle: "Test Album",
            albumArtist: "Test Artist",
            coverArtID: "dl-alb-1",
            streamURL: streamURL
        )

        // Wait up to 3s for URLSessionDownloadTask completion
        for _ in 0..<60 {
            if downloadManager.isTrackDownloaded(track.id) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        #expect(downloadManager.isTrackDownloaded(track.id) == true)
        #expect(state.withLock { $0.streamRequestsCount } == 1)
        guard let localURL = downloadManager.localFileURL(forTrackID: track.id) else {
            Issue.record("Expected downloaded localFileURL")
            return
        }
        #expect(FileManager.default.fileExists(atPath: localURL.path))
        #expect(downloadManager.totalDownloadedBytes == Int64(samplePayload.count))
        #expect(downloadManager.downloadedAlbums.count == 1)

        // Ensure DigitalAudioPlayerEngine resolves to the managed offline file without hitting HTTP
        let engine = DigitalAudioPlayerEngine()
        engine.offlineDownloads = downloadManager
        MockFeatureURLProtocol.handler = { @Sendable _ in
            Issue.record("Playback engine must not stream over HTTP when track is downloaded offline")
            throw URLError(.notConnectedToInternet)
        }
        let resolvedURL = try await engine.resolvePlayableFileURL(for: track)
        #expect(resolvedURL == localURL)

        // Persistence across app restarts (new OfflineDownloadManager reading same manifest)
        downloadManager.applyRatingUpdate(trackID: track.id, rating: 5)
        let reloadedManager = OfflineDownloadManager(
            storageRootURL: downloadsRoot,
            archiveStore: store,
            sessionConfiguration: urlConfig
        )
        #expect(reloadedManager.isTrackDownloaded(track.id) == true)
        #expect(reloadedManager.recordsByTrackID[track.id]?.userRating == 5)
        #expect(reloadedManager.recordsByTrackID[track.id]?.playCount == 7)

        // Remove single download and confirm file & state are cleared dynamically
        reloadedManager.removeDownload(trackID: track.id)
        #expect(reloadedManager.isTrackDownloaded(track.id) == false)
        #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
        #expect(reloadedManager.state(forTrackID: track.id) == .notDownloaded)
        #expect(reloadedManager.totalDownloadedBytes == 0)

        // Re-download the same track immediately without restarting anything
        MockFeatureURLProtocol.handler = { @Sendable request in
            let url = try #require(request.url)
            state.withLock { $0.streamRequestsCount += 1 }
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "audio/flac"]
            )!
            return (response, samplePayload)
        }
        reloadedManager.downloadTrack(
            track,
            albumTitle: "Test Album",
            albumArtist: "Test Artist",
            coverArtID: "dl-alb-1",
            streamURL: streamURL
        )
        for _ in 0..<60 {
            if reloadedManager.isTrackDownloaded(track.id) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(reloadedManager.isTrackDownloaded(track.id) == true)
        #expect(state.withLock { $0.streamRequestsCount } == 2)

        // Remove whole album download
        reloadedManager.removeAlbumDownload(albumID: "dl-alb-1")
        #expect(reloadedManager.downloadedTrackCount == 0)
    }

    @Test("NavidromeServerManager syncs cross-device stats, persists snapshot, and updates ratings live")
    @MainActor
    func serverManagerRatingsAndCrossDeviceStatsSync() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let archiveRoot = root.appendingPathComponent("Archive")
        let downloadsRoot = root.appendingPathComponent("Downloads")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MetadataArchiveStore(rootDirectory: archiveRoot)
        let downloads = OfflineDownloadManager(storageRootURL: downloadsRoot, archiveStore: store)
        let serverID = UUID()
        let config = NavidromeServerConfig(
            id: serverID,
            name: "Sync Server",
            baseURL: URL(string: "https://navidrome.example.invalid")!,
            username: "listener"
        )

        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.protocolClasses = [MockFeatureURLProtocol.self]
        let client = NavidromeClient(config: config, passwordOverride: "pw", session: URLSession(configuration: urlConfig))
        defer { MockFeatureURLProtocol.handler = nil }

        let state = MockFeatureState()

        MockFeatureURLProtocol.handler = { @Sendable request in
            let url = try #require(request.url)
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let params = Dictionary(
                (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
                uniquingKeysWith: { _, latest in latest }
            )
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!

            if url.path.hasSuffix("setRating.view") {
                state.withLock { box in
                    box.lastSubmittedRating = params["rating"]
                    if let r = Int(params["rating"] ?? ""), params["id"] == "sync-s1" {
                        box.remoteSongRating = r
                    }
                }
                return (response, try JSONSerialization.data(withJSONObject: ["subsonic-response": ["status": "ok", "version": "1.16.1"]]))
            }

            let (currentPlayCount, currentRating) = state.withLock { ($0.remoteSongPlayCount, $0.remoteSongRating) }

            if url.path.hasSuffix("getAlbumList2.view") {
                let offset = Int(params["offset"] ?? "0") ?? 0
                let albums: [[String: Any]] = offset == 0
                    ? [
                        [
                            "id": "sync-a1",
                            "name": "Homework",
                            "artist": "Daft Punk",
                            "songCount": 1,
                            "duration": 300,
                            "userRating": 5,
                            "playCount": currentPlayCount
                        ]
                    ]
                    : []
                let json: [String: Any] = [
                    "subsonic-response": [
                        "status": "ok",
                        "version": "1.16.1",
                        "albumList2": ["album": albums]
                    ]
                ]
                return (response, try JSONSerialization.data(withJSONObject: json))
            }

            if url.path.hasSuffix("search3.view") {
                let offset = Int(params["songOffset"] ?? "0") ?? 0
                let songs: [[String: Any]] = offset == 0
                    ? [
                        [
                            "id": "sync-s1",
                            "title": "Around the World",
                            "artist": "Daft Punk",
                            "album": "Homework",
                            "albumId": "sync-a1",
                            "track": 1,
                            "duration": 300,
                            "suffix": "flac",
                            "userRating": currentRating,
                            "playCount": currentPlayCount,
                            "played": "2026-11-15T17:00:00Z"
                        ]
                    ]
                    : []
                let json: [String: Any] = [
                    "subsonic-response": [
                        "status": "ok",
                        "version": "1.16.1",
                        "searchResult3": [
                            "artist": [],
                            "album": [],
                            "song": songs
                        ]
                    ]
                ]
                return (response, try JSONSerialization.data(withJSONObject: json))
            }

            return (response, try JSONSerialization.data(withJSONObject: ["subsonic-response": ["status": "ok", "version": "1.16.1"]]))
        }

        let initialTrack = DigitalTrack(
            id: "sync-s1",
            title: "Around the World",
            artist: "Daft Punk",
            album: "Homework",
            albumID: "sync-a1",
            trackNumber: 1,
            discNumber: 1,
            duration: 300,
            fileExtension: "flac",
            source: .navidrome(serverID: serverID)
        )
        let initialAlbum = DigitalAlbum(
            id: "sync-a1",
            title: "Homework",
            artist: "Daft Punk",
            trackCount: 1,
            duration: 300,
            source: .navidrome(serverID: serverID),
            tracks: [initialTrack]
        )

        let manager = NavidromeServerManager(
            archiveStore: store,
            offlineDownloads: downloads,
            loadSavedConfiguration: false
        )
        let engine = DigitalAudioPlayerEngine()
        manager.configureForTesting(config: config, client: client, albums: [initialAlbum])
        manager.registerIfConfigured(on: engine)
        engine.loadQueue([initialTrack], startAt: 0, autoPlay: false)

        await manager.syncLibraryStats(showProgress: true)
        #expect(manager.trackStatsByID["sync-s1"]?.playCount == 24)
        #expect(manager.trackStatsByID["sync-s1"]?.userRating == 4)
        #expect(manager.albumStatsByID["sync-a1"]?.playCount == 24)
        #expect(manager.allSyncedTracks.first?.playCount == 24)
        #expect(engine.currentTrack?.playCount == 24)

        // Simulate rating track to 5 stars and verifying optimistic + server update + engine sync
        manager.setRating(5, forTrack: initialTrack)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(state.withLock { $0.lastSubmittedRating } == "5")
        #expect(manager.trackStatsByID["sync-s1"]?.userRating == 5)
        #expect(engine.currentTrack?.userRating == 5)

        // Simulate playback from another device increasing playCount to 29 and syncing
        state.withLock { $0.remoteSongPlayCount = 29 }
        await manager.syncLibraryStats(showProgress: false)
        #expect(manager.trackStatsByID["sync-s1"]?.playCount == 29)
        #expect(manager.albumStatsByID["sync-a1"]?.playCount == 29)

        // Wait briefly for detached stats snapshot persistence and verify reload
        try await Task.sleep(nanoseconds: 150_000_000)
        let persistedSnapshot = try #require(store.loadStatsSnapshot(for: config))
        #expect(persistedSnapshot.trackStatsByID["sync-s1"]?.playCount == 29)
        #expect(persistedSnapshot.albumStatsByID["sync-a1"]?.playCount == 29)
    }

    @Test("DigitalCatalogSorter sorts albums and tracks across name, track number, rating, recently added, most played, artist, and reversed order")
    func catalogSorterOrdersAlbumsAndTracksCorrectly() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        let albumBeta = DigitalAlbum(
            id: "a-beta",
            title: "Beta Album",
            artist: "Zed Artist",
            year: 2020,
            trackCount: 10,
            duration: 1800,
            userRating: 5,
            playCount: 15,
            addedAt: baseDate.addingTimeInterval(100),
            source: .local
        )
        let albumAlpha = DigitalAlbum(
            id: "a-alpha",
            title: "Alpha Album",
            artist: "Amy Artist",
            year: 2018,
            trackCount: 8,
            duration: 1500,
            userRating: 0,
            playCount: 40,
            addedAt: baseDate.addingTimeInterval(300),
            source: .local
        )
        let albumGamma = DigitalAlbum(
            id: "a-gamma",
            title: "Gamma Album",
            artist: "Amy Artist",
            year: 2015,
            trackCount: 12,
            duration: 2100,
            userRating: 3,
            playCount: 5,
            addedAt: nil,
            source: .local
        )
        let derivedRatings: [String: Double] = ["a-alpha": 4.5]
        let albums = [albumBeta, albumGamma, albumAlpha]

        #expect(
            DigitalCatalogSorter.sortAlbums(albums, by: .name).map(\.id)
                == ["a-alpha", "a-beta", "a-gamma"]
        )
        #expect(
            DigitalCatalogSorter.sortAlbums(albums, by: .name, reversed: true).map(\.id)
                == ["a-gamma", "a-beta", "a-alpha"]
        )
        #expect(
            DigitalCatalogSorter.sortAlbums(albums, by: .recentlyAdded).map(\.id)
                == ["a-alpha", "a-beta", "a-gamma"]
        )
        #expect(
            DigitalCatalogSorter.sortAlbums(albums, by: .recentlyAdded, reversed: true).map(\.id)
                == ["a-gamma", "a-beta", "a-alpha"]
        )
        #expect(
            DigitalCatalogSorter.sortAlbums(
                albums,
                by: .highestRated,
                derivedRatingsByAlbumID: derivedRatings
            ).map(\.id) == ["a-beta", "a-alpha", "a-gamma"]
        )
        #expect(
            DigitalCatalogSorter.sortAlbums(albums, by: .mostPlayed).map(\.id)
                == ["a-alpha", "a-beta", "a-gamma"]
        )
        #expect(
            DigitalCatalogSorter.sortAlbums(albums, by: .artist).map(\.id)
                == ["a-gamma", "a-alpha", "a-beta"]
        )

        let t1A = DigitalTrack(
            id: "t1-a",
            title: "Zebra Intro",
            artist: "Artist X",
            album: "Album Two",
            albumID: "alb-2",
            trackNumber: 1,
            discNumber: 1,
            duration: 180,
            fileExtension: "flac",
            userRating: 3,
            playCount: 5,
            addedAt: baseDate.addingTimeInterval(200),
            source: .local
        )
        let t1B = DigitalTrack(
            id: "t1-b",
            title: "Amber Overture",
            artist: "Artist Y",
            album: "Album One",
            albumID: "alb-1",
            trackNumber: 1,
            discNumber: 1,
            duration: 200,
            fileExtension: "flac",
            userRating: 5,
            playCount: 25,
            addedAt: baseDate.addingTimeInterval(50),
            source: .local
        )
        let t2 = DigitalTrack(
            id: "t2",
            title: "Middle Song",
            artist: "Artist X",
            album: "Album Two",
            albumID: "alb-2",
            trackNumber: 2,
            discNumber: 1,
            duration: 210,
            fileExtension: "flac",
            userRating: 4,
            playCount: 12,
            addedAt: baseDate.addingTimeInterval(400),
            source: .local
        )
        let t10 = DigitalTrack(
            id: "t10",
            title: "Finale",
            artist: "Artist X",
            album: "Album Two",
            albumID: "alb-2",
            trackNumber: 10,
            discNumber: 1,
            duration: 240,
            fileExtension: "flac",
            userRating: 1,
            playCount: 2,
            addedAt: nil,
            source: .local
        )
        let tracks = [t10, t2, t1A, t1B]

        #expect(
            DigitalCatalogSorter.sortTracks(tracks, by: .name).map(\.id)
                == ["t1-b", "t10", "t2", "t1-a"]
        )
        // Track number sorting groups every Track 1 first, then Track 2, then Track 10
        #expect(
            DigitalCatalogSorter.sortTracks(tracks, by: .trackNumber).map(\.id)
                == ["t1-b", "t1-a", "t2", "t10"]
        )
        #expect(
            DigitalCatalogSorter.sortTracks(tracks, by: .trackNumber, reversed: true).map(\.id)
                == ["t10", "t2", "t1-b", "t1-a"]
        )
        #expect(
            DigitalCatalogSorter.sortTracks(tracks, by: .highestRated).map(\.id)
                == ["t1-b", "t2", "t1-a", "t10"]
        )
        #expect(
            DigitalCatalogSorter.sortTracks(tracks, by: .recentlyAdded).map(\.id)
                == ["t2", "t1-a", "t1-b", "t10"]
        )
        #expect(
            DigitalCatalogSorter.sortTracks(tracks, by: .mostPlayed).map(\.id)
                == ["t1-b", "t2", "t1-a", "t10"]
        )
    }
}

private final class MockFeatureState: @unchecked Sendable {
    struct Storage {
        var recordedRatings: [(id: String, rating: String)] = []
        var streamRequestsCount: Int = 0
        var remoteSongPlayCount: Int = 24
        var remoteSongRating: Int = 4
        var lastSubmittedRating: String? = nil
    }

    private let lock = NSLock()
    private var storage = Storage()

    func withLock<R>(_ body: (inout Storage) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
}

private final class MockFeatureURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("Navidrome Metadata Source & Caching Settings Tests", .serialized)
struct NavidromeMetadataSettingsTests {

    @MainActor
    @Test("Metadata source and sub-settings default correctly and persist in UserDefaults")
    func settingsDefaultsAndPersistence() throws {
        let suiteName = "NavidromeSettingsDefaults_\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("NavMetaDefaults_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MetadataArchiveStore(rootDirectory: root)
        let manager = NavidromeServerManager(
            archiveStore: store,
            artworkService: CDOnlineArtworkService(archiveStore: store),
            loadSavedConfiguration: false,
            userDefaults: defaults
        )

        #expect(manager.metadataSource == .navidrome)
        #expect(manager.downloadDiscArtworkInNavidromeMode == false)
        #expect(manager.cacheNavidromeMetadataToDisk == true)
        #expect(manager.shouldCacheMetadataToDisk == true)

        manager.downloadDiscArtworkInNavidromeMode = true
        manager.cacheNavidromeMetadataToDisk = false

        #expect(manager.shouldCacheMetadataToDisk == false)

        // When switched to opt-in MusicBrainz mode, disk caching remains enabled even if the Navidrome sub-toggle is false.
        manager.metadataSource = .musicBrainz
        #expect(manager.shouldCacheMetadataToDisk == true)

        manager.metadataSource = .navidrome
        manager.downloadDiscArtworkInNavidromeMode = true
        let reloaded = NavidromeServerManager(
            archiveStore: store,
            artworkService: CDOnlineArtworkService(archiveStore: store),
            loadSavedConfiguration: false,
            userDefaults: defaults
        )
        #expect(reloaded.metadataSource == .navidrome)
        #expect(reloaded.downloadDiscArtworkInNavidromeMode == true)
        #expect(reloaded.cacheNavidromeMetadataToDisk == false)
        #expect(reloaded.shouldCacheMetadataToDisk == false)
    }

    @MainActor
    @Test("Navidrome mode without disc download keeps server metadata/cover, skips MusicBrainz, and overrides stale MB cache")
    func navidromeModePreservesServerMetadataWithoutDiscDownload() async throws {
        let suiteName = "NavidromeMetaNoDisc_\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("NavMetaNoDisc_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MetadataArchiveStore(rootDirectory: root)
        let serverID = UUID()
        let config = NavidromeServerConfig(
            id: serverID,
            name: "NAS Navidrome",
            baseURL: URL(string: "https://mock-navidrome-meta.local")!,
            username: "listener"
        )
        store.registerServerConfig(config)

        let navCoverCG = try #require(Self.makeSolidCGImage(width: 80, height: 80, red: 210, green: 35, blue: 35))
        let navCoverPNG = try #require(Self.makePNGData(from: navCoverCG))
        let staleMBCoverCG = try #require(Self.makeSolidCGImage(width: 80, height: 80, red: 35, green: 60, blue: 220))
        let staleMBDiscCG = try #require(Self.makeSolidCGImage(width: 80, height: 80, red: 35, green: 210, blue: 60))

        // Seed a stale MusicBrainz archive to verify Navidrome mode ignores it.
        let staleAlbum = DigitalAlbum(
            id: "alb-meta-1",
            title: "Stale MusicBrainz Album",
            artist: "Stale MusicBrainz Artist",
            year: 2021,
            genre: "Pop",
            trackCount: 1,
            duration: 185,
            coverArtID: "cov-nav-1",
            musicBrainzID: "mb-stale-rel",
            source: .navidrome(serverID: serverID),
            tracks: [
                DigitalTrack(
                    id: "trk-meta-1",
                    title: "Stale MusicBrainz Track",
                    artist: "Stale MusicBrainz Artist",
                    album: "Stale MusicBrainz Album",
                    albumID: "alb-meta-1",
                    trackNumber: 1,
                    discNumber: 1,
                    year: 2021,
                    genre: "Pop",
                    duration: 185,
                    fileExtension: "flac",
                    coverArtID: "cov-nav-1",
                    source: .navidrome(serverID: serverID)
                )
            ]
        )
        store.saveDigitalAlbum(
            staleAlbum,
            resolvedTracks: [
                MBResolvedTrackMetadata(discNumber: 1, trackNumber: 1, title: "Stale MusicBrainz Track", artist: "Stale MusicBrainz Artist", recordingID: "mb-rec-stale")
            ],
            releaseID: "mb-stale-rel",
            releaseGroupID: "mb-stale-rg",
            candidateReleaseIDs: ["mb-stale-rel"],
            coverLookupDone: true,
            frontCoverCG: staleMBCoverCG,
            discCG: staleMBDiscCG,
            backdropCG: staleMBCoverCG
        )

        let state = MockSettingsNetworkState()
        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.protocolClasses = [MockSettingsURLProtocol.self]
        MockSettingsURLProtocol.handler = { @Sendable request in
            try Self.handleMockRequest(
                request,
                state: state,
                navAlbumID: "alb-meta-1",
                navAlbumTitle: "Server Tagged Album",
                navArtist: "Server Tagged Artist",
                navTrackID: "trk-meta-1",
                navTrackTitle: "01 Server Track Title",
                navCoverPNG: navCoverPNG,
                mbAlbumTitle: "MB Should Not Be Called",
                mbTrackTitle: "MB Track Should Not Be Called",
                mbFrontPNG: navCoverPNG,
                mbDiscPNG: navCoverPNG
            )
        }
        defer { MockSettingsURLProtocol.handler = nil }

        let session = URLSession(configuration: urlConfig)
        let artworkService = CDOnlineArtworkService(archiveStore: store, session: session)
        let client = NavidromeClient(
            config: config,
            passwordOverride: "secret",
            session: session,
            artCacheDirectory: root.appendingPathComponent("ClientArtCache", isDirectory: true)
        )
        let manager = NavidromeServerManager(
            archiveStore: store,
            artworkService: artworkService,
            loadSavedConfiguration: false,
            userDefaults: defaults
        )
        manager.metadataSource = .navidrome
        manager.downloadDiscArtworkInNavidromeMode = false
        manager.cacheNavidromeMetadataToDisk = true
        manager.configureForTesting(config: config, client: client, albums: [])

        await manager.refreshCatalog()
        #expect(manager.albums.first?.title == "Server Tagged Album")
        #expect(manager.albums.first?.artist == "Server Tagged Artist")

        let summary = try #require(manager.albums.first)
        await manager.loadAlbumDetails(summary)

        #expect(manager.selectedAlbum?.title == "Server Tagged Album")
        #expect(manager.selectedAlbum?.artist == "Server Tagged Artist")
        #expect(manager.selectedAlbum?.year == 2004)
        #expect(manager.selectedAlbum?.genre == "Jazz")
        #expect(manager.selectedAlbum?.tracks.first?.title == "01 Server Track Title")
        #expect(manager.albumDiscImages["alb-meta-1"] == nil)
        #expect(manager.albumFrontCovers["alb-meta-1"] != nil)

        // MusicBrainz and CoverArtArchive must never be contacted when disc download is disabled.
        let (mbRequests, caaRequests) = state.withLock { ($0.mbRequestCount, $0.caaRequestCount) }
        #expect(mbRequests == 0)
        #expect(caaRequests == 0)

        let bundle = try #require(store.loadDigitalAlbum(for: summary))
        #expect(bundle.info.archivedAsNavidromeOriginal == true)
        #expect(bundle.info.useOriginalSourceMetadata == false)
        #expect(bundle.info.discLookupDone == false)
        #expect(bundle.info.albumTitle == "Server Tagged Album")
        #expect(bundle.discCG == nil)
    }

    @MainActor
    @Test("Navidrome mode with disc download fetches only CD disc artwork while keeping Navidrome metadata and cover")
    func navidromeModeDownloadsDiscArtOnlyAndPreservesServerMetadataAndCover() async throws {
        let suiteName = "NavidromeMetaWithDisc_\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("NavMetaWithDisc_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MetadataArchiveStore(rootDirectory: root)
        let serverID = UUID()
        let config = NavidromeServerConfig(
            id: serverID,
            name: "NAS Navidrome",
            baseURL: URL(string: "https://mock-navidrome-disc.local")!,
            username: "listener"
        )
        store.registerServerConfig(config)

        let navCoverCG = try #require(Self.makeSolidCGImage(width: 80, height: 80, red: 200, green: 30, blue: 30))
        let navCoverPNG = try #require(Self.makePNGData(from: navCoverCG))
        let mbFrontCG = try #require(Self.makeSolidCGImage(width: 80, height: 80, red: 20, green: 50, blue: 220))
        let mbFrontPNG = try #require(Self.makePNGData(from: mbFrontCG))
        let mbDiscCG = try #require(Self.makeRingDiscCGImage(size: 160))
        let mbDiscPNG = try #require(Self.makePNGData(from: mbDiscCG))

        let state = MockSettingsNetworkState()
        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.protocolClasses = [MockSettingsURLProtocol.self]
        MockSettingsURLProtocol.handler = { @Sendable request in
            try Self.handleMockRequest(
                request,
                state: state,
                navAlbumID: "alb-disc-1",
                navAlbumTitle: "My Carefully Tagged Album",
                navArtist: "My Custom Artist",
                navTrackID: "trk-disc-1",
                navTrackTitle: "01 My Custom Track",
                navCoverPNG: navCoverPNG,
                mbAlbumTitle: "MusicBrainz Overwrite Title",
                mbTrackTitle: "MusicBrainz Overwrite Track",
                mbFrontPNG: mbFrontPNG,
                mbDiscPNG: mbDiscPNG
            )
        }
        defer { MockSettingsURLProtocol.handler = nil }

        let session = URLSession(configuration: urlConfig)
        let artworkService = CDOnlineArtworkService(archiveStore: store, session: session)
        let client = NavidromeClient(
            config: config,
            passwordOverride: "secret",
            session: session,
            artCacheDirectory: root.appendingPathComponent("ClientArtCache", isDirectory: true)
        )
        let manager = NavidromeServerManager(
            archiveStore: store,
            artworkService: artworkService,
            loadSavedConfiguration: false,
            userDefaults: defaults
        )
        manager.metadataSource = .navidrome
        manager.downloadDiscArtworkInNavidromeMode = true
        manager.cacheNavidromeMetadataToDisk = true
        manager.configureForTesting(config: config, client: client, albums: [])

        await manager.refreshCatalog()
        let summary = try #require(manager.albums.first)
        await manager.loadAlbumDetails(summary)

        // Metadata and front cover remain Navidrome's, while disc image comes from MusicBrainz/CAA.
        #expect(manager.selectedAlbum?.title == "My Carefully Tagged Album")
        #expect(manager.selectedAlbum?.artist == "My Custom Artist")
        #expect(manager.selectedAlbum?.tracks.first?.title == "01 My Custom Track")
        #expect(manager.albumFrontCovers["alb-disc-1"] != nil)
        #expect(manager.albumDiscImages["alb-disc-1"] != nil)

        let (mbRequests, caaRequests) = state.withLock { ($0.mbRequestCount, $0.caaRequestCount) }
        #expect(mbRequests > 0)
        #expect(caaRequests > 0)

        let bundle = try #require(store.loadDigitalAlbum(for: summary))
        #expect(bundle.info.archivedAsNavidromeOriginal == true)
        #expect(bundle.info.discLookupDone == true)
        #expect(bundle.info.albumTitle == "My Carefully Tagged Album")
        #expect(bundle.discCG != nil)

        // Turning disc download off hides the disc image; turning it back on restores it from archive.
        manager.downloadDiscArtworkInNavidromeMode = false
        #expect(manager.albumDiscImages["alb-disc-1"] == nil)

        manager.downloadDiscArtworkInNavidromeMode = true
        for _ in 0..<25 where manager.albumDiscImages["alb-disc-1"] == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(manager.albumDiscImages["alb-disc-1"] != nil)
    }

    @MainActor
    @Test("NAS-only mode writes zero Navidrome metadata or cover files to disk and clearNavidromeDiskCache preserves local archives")
    func nasOnlyModeWritesNoDiskCacheAndClearCacheIsScoped() async throws {
        let suiteName = "NavidromeNASOnly_\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("NavNASOnly_\(UUID().uuidString)", isDirectory: true)
        let artCacheDir = root.appendingPathComponent("ClientArtCache", isDirectory: true)
        let archiveRoot = root.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archiveRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MetadataArchiveStore(rootDirectory: archiveRoot)
        let serverID = UUID()
        let config = NavidromeServerConfig(
            id: serverID,
            name: "NAS Navidrome",
            baseURL: URL(string: "https://mock-navidrome-nas.local")!,
            username: "listener"
        )
        store.registerServerConfig(config)

        let navCoverCG = try #require(Self.makeSolidCGImage(width: 80, height: 80, red: 200, green: 30, blue: 30))
        let navCoverPNG = try #require(Self.makePNGData(from: navCoverCG))
        let mbFrontCG = try #require(Self.makeSolidCGImage(width: 80, height: 80, red: 20, green: 50, blue: 220))
        let mbFrontPNG = try #require(Self.makePNGData(from: mbFrontCG))
        let mbDiscCG = try #require(Self.makeRingDiscCGImage(size: 160))
        let mbDiscPNG = try #require(Self.makePNGData(from: mbDiscCG))

        let state = MockSettingsNetworkState()
        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.protocolClasses = [MockSettingsURLProtocol.self]
        MockSettingsURLProtocol.handler = { @Sendable request in
            try Self.handleMockRequest(
                request,
                state: state,
                navAlbumID: "alb-nas-1",
                navAlbumTitle: "NAS Album Title",
                navArtist: "NAS Artist",
                navTrackID: "trk-nas-1",
                navTrackTitle: "01 NAS Track",
                navCoverPNG: navCoverPNG,
                mbAlbumTitle: "MB Unused Title",
                mbTrackTitle: "MB Unused Track",
                mbFrontPNG: mbFrontPNG,
                mbDiscPNG: mbDiscPNG
            )
        }
        defer { MockSettingsURLProtocol.handler = nil }

        let session = URLSession(configuration: urlConfig)
        let artworkService = CDOnlineArtworkService(archiveStore: store, session: session)
        let client = NavidromeClient(
            config: config,
            passwordOverride: "secret",
            session: session,
            artCacheDirectory: artCacheDir
        )
        let manager = NavidromeServerManager(
            archiveStore: store,
            artworkService: artworkService,
            loadSavedConfiguration: false,
            userDefaults: defaults
        )
        manager.metadataSource = .navidrome
        manager.downloadDiscArtworkInNavidromeMode = true
        manager.cacheNavidromeMetadataToDisk = false
        manager.configureForTesting(config: config, client: client, albums: [])

        await manager.refreshCatalog()
        let summary = try #require(manager.albums.first)
        await manager.loadAlbumDetails(summary)
        manager.setRating(5, forAlbum: summary)
        await manager.syncLibraryStats()

        #expect(manager.selectedAlbum?.title == "NAS Album Title")
        #expect(manager.selectedAlbum?.tracks.first?.title == "01 NAS Track")
        #expect(manager.albumFrontCovers["alb-nas-1"] != nil)
        #expect(manager.albumDiscImages["alb-nas-1"] != nil)

        // Zero Navidrome album bundles, server snapshots, or client disk cover cache files written!
        #expect(store.loadDigitalAlbum(for: summary) == nil)
        #expect(store.loadCatalogSnapshot(for: config) == nil)
        #expect(store.loadStatsSnapshot(for: config) == nil)
        let albumsDirContents = (try? FileManager.default.contentsOfDirectory(
            at: archiveRoot.appendingPathComponent("Albums", isDirectory: true),
            includingPropertiesForKeys: nil
        )) ?? []
        #expect(albumsDirContents.isEmpty)
        let artCacheContents = (try? FileManager.default.contentsOfDirectory(
            at: artCacheDir,
            includingPropertiesForKeys: nil
        )) ?? []
        #expect(artCacheContents.isEmpty)

        // Seed both a local archive and a Navidrome cached archive + art file, then test clearNavidromeDiskCache().
        let localAlbum = DigitalAlbum(
            id: "local-alb-1",
            title: "Local Kept Album",
            artist: "Local Artist",
            trackCount: 1,
            duration: 120,
            source: .local,
            tracks: []
        )
        store.saveDigitalAlbum(
            localAlbum,
            resolvedTracks: [],
            releaseID: nil,
            releaseGroupID: nil,
            candidateReleaseIDs: nil,
            coverLookupDone: true,
            frontCoverCG: navCoverCG,
            discCG: nil,
            backdropCG: nil
        )
        store.saveDigitalAlbum(
            summary,
            resolvedTracks: [],
            releaseID: nil,
            releaseGroupID: nil,
            candidateReleaseIDs: nil,
            coverLookupDone: true,
            frontCoverCG: navCoverCG,
            discCG: mbDiscCG,
            backdropCG: navCoverCG,
            archivedAsNavidromeOriginal: true
        )
        await client.clearMemoryArtCache()
        _ = try await client.fetchCoverArtData(coverArtID: "cov-nav-1", size: 600, cacheToDisk: true)
        #expect(store.loadDigitalAlbum(for: summary) != nil)
        #expect(store.loadDigitalAlbum(for: localAlbum) != nil)
        let populatedArtCache = (try? FileManager.default.contentsOfDirectory(at: artCacheDir, includingPropertiesForKeys: nil)) ?? []
        #expect(!populatedArtCache.isEmpty)

        manager.clearNavidromeDiskCache()
        for _ in 0..<25 where store.loadDigitalAlbum(for: summary) != nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(store.loadDigitalAlbum(for: summary) == nil)
        #expect(store.loadDigitalAlbum(for: localAlbum) != nil)
        let clearedArtCache = (try? FileManager.default.contentsOfDirectory(at: artCacheDir, includingPropertiesForKeys: nil)) ?? []
        #expect(clearedArtCache.isEmpty)
    }

    @MainActor
    @Test("Switching back from Navidrome mode to MusicBrainz re-enriches auto-cached albums while preserving per-album opt-outs")
    func switchingBackToMusicBrainzReEnrichesWhileHonoringPerAlbumOptOut() async throws {
        let suiteName = "NavidromeSwitchBack_\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("NavSwitchBack_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MetadataArchiveStore(rootDirectory: root)
        let serverID = UUID()
        let config = NavidromeServerConfig(
            id: serverID,
            name: "NAS Navidrome",
            baseURL: URL(string: "https://mock-navidrome-switch.local")!,
            username: "listener"
        )
        store.registerServerConfig(config)

        let navCoverCG = try #require(Self.makeSolidCGImage(width: 80, height: 80, red: 200, green: 30, blue: 30))
        let navCoverPNG = try #require(Self.makePNGData(from: navCoverCG))
        let mbFrontCG = try #require(Self.makeSolidCGImage(width: 80, height: 80, red: 20, green: 50, blue: 220))
        let mbFrontPNG = try #require(Self.makePNGData(from: mbFrontCG))
        let mbDiscCG = try #require(Self.makeRingDiscCGImage(size: 160))
        let mbDiscPNG = try #require(Self.makePNGData(from: mbDiscCG))

        let state = MockSettingsNetworkState()
        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.protocolClasses = [MockSettingsURLProtocol.self]
        MockSettingsURLProtocol.handler = { @Sendable request in
            try Self.handleMockRequest(
                request,
                state: state,
                navAlbumID: "alb-auto-1",
                navAlbumTitle: "Auto Cached Server Album",
                navArtist: "Server Artist",
                navTrackID: "trk-auto-1",
                navTrackTitle: "01 Server Track",
                navCoverPNG: navCoverPNG,
                mbAlbumTitle: "MusicBrainz Enriched Album",
                mbTrackTitle: "MusicBrainz Enriched Track",
                mbFrontPNG: mbFrontPNG,
                mbDiscPNG: mbDiscPNG
            )
        }
        defer { MockSettingsURLProtocol.handler = nil }

        let session = URLSession(configuration: urlConfig)
        let artworkService = CDOnlineArtworkService(archiveStore: store, session: session)
        let client = NavidromeClient(
            config: config,
            passwordOverride: "secret",
            session: session,
            artCacheDirectory: root.appendingPathComponent("ClientArtCache", isDirectory: true)
        )
        let manager = NavidromeServerManager(
            archiveStore: store,
            artworkService: artworkService,
            loadSavedConfiguration: false,
            userDefaults: defaults
        )
        manager.metadataSource = .navidrome
        manager.downloadDiscArtworkInNavidromeMode = false
        manager.cacheNavidromeMetadataToDisk = true
        manager.configureForTesting(config: config, client: client, albums: [])

        // Seed an explicit per-album opt-out archive (e.g., user hit "Use Navidrome Original Data" in CoverArtPickerSheet).
        let optedOutAlbum = DigitalAlbum(
            id: "alb-optout-1",
            title: "Explicit Opt-Out Server Album",
            artist: "Opt-Out Artist",
            year: 2001,
            genre: "Rock",
            trackCount: 1,
            duration: 200,
            coverArtID: "cov-nav-1",
            source: .navidrome(serverID: serverID),
            tracks: [
                DigitalTrack(
                    id: "trk-optout-1",
                    title: "01 Opt-Out Track",
                    artist: "Opt-Out Artist",
                    album: "Explicit Opt-Out Server Album",
                    albumID: "alb-optout-1",
                    trackNumber: 1,
                    discNumber: 1,
                    duration: 200,
                    fileExtension: "flac",
                    coverArtID: "cov-nav-1",
                    source: .navidrome(serverID: serverID)
                )
            ]
        )
        store.saveDigitalAlbum(
            optedOutAlbum,
            resolvedTracks: [],
            releaseID: nil,
            releaseGroupID: nil,
            candidateReleaseIDs: nil,
            coverLookupDone: true,
            frontCoverCG: navCoverCG,
            discCG: nil,
            backdropCG: navCoverCG,
            clearExistingDiscIfNil: true,
            useOriginalSourceMetadata: true,
            discLookupDone: false,
            archivedAsNavidromeOriginal: true
        )

        await manager.refreshCatalog()
        let autoSummary = try #require(manager.albums.first)
        await manager.loadAlbumDetails(autoSummary)
        #expect(manager.selectedAlbum?.title == "Auto Cached Server Album")

        // Switch globally back to MusicBrainz mode and allow automatic re-enrichment to finish.
        manager.metadataSource = .musicBrainz
        for _ in 0..<80 where manager.selectedAlbum?.title != "MusicBrainz Enriched Album" || manager.albumDiscImages["alb-auto-1"] == nil {
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(manager.selectedAlbum?.title == "MusicBrainz Enriched Album")
        #expect(manager.selectedAlbum?.tracks.first?.title == "MusicBrainz Enriched Track")
        #expect(manager.albumDiscImages["alb-auto-1"] != nil)

        // Meanwhile the explicitly opted-out album still resolves to Navidrome data in .musicBrainz mode.
        let optOutResult = await artworkService.resolveMetadataAndArtwork(for: optedOutAlbum)
        #expect(optOutResult.albumTitle == "Explicit Opt-Out Server Album")
        #expect(optOutResult.discImage == nil)
    }

    @Test("LocalCredentialVault encrypts passwords on disk with strict permissions and zero Keychain calls")
    func localCredentialVaultEncryptsPersistsAndCleansUp() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CredentialVaultTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let vault = LocalCredentialVault(directoryURL: root)
        let navID = UUID().uuidString
        let smbID = UUID().uuidString

        // Reading or deleting before anything is saved does not create files on disk.
        #expect(vault.load(service: "com.iDigiPlayer.navidrome", account: navID) == nil)
        vault.delete(service: "com.iDigiPlayer.navidrome", account: navID)
        #expect(!FileManager.default.fileExists(atPath: root.path))

        let navSecret = "super-secret-navidrome-passphrase-123!"
        let smbSecret = "nas-share-password-456!"
        #expect(vault.save(navSecret, service: "com.iDigiPlayer.navidrome", account: navID))
        #expect(vault.save(smbSecret, service: "com.iDigiPlayer.smb", account: smbID))

        // Verify persistence across a fresh vault instance pointing at the same directory.
        let reloadedVault = LocalCredentialVault(directoryURL: root)
        #expect(reloadedVault.load(service: "com.iDigiPlayer.navidrome", account: navID) == navSecret)
        #expect(reloadedVault.load(service: "com.iDigiPlayer.smb", account: smbID) == smbSecret)

        // Verify password updates work in-place.
        let updatedNavSecret = "rotated-navidrome-password-789!"
        #expect(vault.save(updatedNavSecret, service: "com.iDigiPlayer.navidrome", account: navID))
        #expect(reloadedVault.load(service: "com.iDigiPlayer.navidrome", account: navID) == updatedNavSecret)

        // Verify ciphertext on disk does not leak plaintext secrets and permissions are 0700/0600.
        let vaultFile = root.appendingPathComponent("credentials.vault")
        let keyFile = root.appendingPathComponent(".vault-key")
        let ciphertext = try Data(contentsOf: vaultFile)
        #expect(ciphertext.range(of: Data(updatedNavSecret.utf8)) == nil)
        #expect(ciphertext.range(of: Data(smbSecret.utf8)) == nil)

        let dirPerms = try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? Int
        let vaultPerms = try FileManager.default.attributesOfItem(atPath: vaultFile.path)[.posixPermissions] as? Int
        let keyPerms = try FileManager.default.attributesOfItem(atPath: keyFile.path)[.posixPermissions] as? Int
        #expect(dirPerms == 0o700)
        #expect(vaultPerms == 0o600)
        #expect(keyPerms == 0o600)

        // Verify deleting all credentials removes the vault file cleanly.
        vault.delete(service: "com.iDigiPlayer.navidrome", account: navID)
        #expect(reloadedVault.load(service: "com.iDigiPlayer.navidrome", account: navID) == nil)
        #expect(reloadedVault.load(service: "com.iDigiPlayer.smb", account: smbID) == smbSecret)
        vault.delete(service: "com.iDigiPlayer.smb", account: smbID)
        #expect(!FileManager.default.fileExists(atPath: vaultFile.path))

        // Verify tampered ciphertext fails closed instead of crashing.
        try Data("corrupted-payload".utf8).write(to: vaultFile)
        #expect(reloadedVault.load(service: "com.iDigiPlayer.smb", account: smbID) == nil)
    }

    @MainActor
    @Test("AppTutorialController starts on Digital Library, switches on CD Deck transition, and persists completion")
    func appTutorialFlowAndPlacement() throws {
        let suiteName = "AppTutorialTest_\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var mode: AppPlayerMode = .opticalCD
        let controller = AppTutorialController(defaults: defaults)

        controller.startIfFirstLaunch { mode = $0 }
        #expect(controller.isPresented)
        #expect(mode == .digitalLibrary)
        #expect(controller.currentStep == .digitalWelcome)

        // Advance through all Digital Library steps to the View -> CD Deck prompt.
        while controller.currentStep != .switchToCDDeck {
            controller.advance()
        }
        #expect(controller.currentStep == .switchToCDDeck)
        #expect(controller.currentStep.primaryButtonTitle == nil)

        // Switching to CD Deck auto-advances into the CD Deck tour.
        mode = .opticalCD
        controller.handlePlayerModeChange(mode)
        #expect(controller.currentStep == .cdMainLCD)

        // Advance through CD Deck steps through the final P.S. step.
        while controller.currentStep != .psThemes {
            controller.advance()
        }
        #expect(controller.currentStep.sectionTitle == "P.S.")
        #expect(controller.currentStep.primaryButtonTitle == "Finish")
        controller.advance()
        #expect(!controller.isPresented)
        #expect(controller.hasCompletedTutorial)

        // Subsequent first-launch check does not re-open once completed.
        let relaunched = AppTutorialController(defaults: defaults)
        relaunched.startIfFirstLaunch { mode = $0 }
        #expect(!relaunched.isPresented)

        // Replay resets back to Digital Library step 1.
        relaunched.replay { mode = $0 }
        #expect(relaunched.isPresented)
        #expect(mode == .digitalLibrary)
        #expect(relaunched.currentStep == .digitalWelcome)

        // Verify card placement keeps card inside bounds and avoids covering sidebars/wings.
        let container = CGSize(width: 1120, height: 840)
        let card = CGSize(width: 316, height: 190)
        let leftWingRect = CGRect(x: 40, y: 45, width: 252, height: 750)
        let placed = TutorialCardPlacement.bestOrigin(containerSize: container, cardSize: card, targetRect: leftWingRect)
        #expect(placed.x > leftWingRect.maxX)
        #expect(placed.x + card.width <= container.width - 16)
        #expect(placed.y >= 34)

        // Verify horizontal top-bar controls place the card cleanly below rather than over the LCD.
        let volumeRect = CGRect(x: 700, y: 52, width: 170, height: 34)
        let volumeCardOrigin = TutorialCardPlacement.bestOrigin(containerSize: container, cardSize: card, targetRect: volumeRect)
        #expect(volumeCardOrigin.y >= volumeRect.maxY)

        // Verify edge-flush spotlight boxes clamp cleanly inside the window bounds.
        let flushSidebar = CGRect(x: 0, y: 140, width: 210, height: 700)
        let clampedSpotlight = TutorialCardPlacement.spotlightRect(for: flushSidebar, in: container)
        #expect(clampedSpotlight.minX >= 4)
        #expect(clampedSpotlight.maxY <= container.height - 4)
    }

    // MARK: - Helpers

    private static func makeSolidCGImage(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8) -> CGImage? {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.setFillColor(red: CGFloat(red) / 255.0, green: CGFloat(green) / 255.0, blue: CGFloat(blue) / 255.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    private static func makeRingDiscCGImage(size: Int) -> CGImage? {
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        let inset = CGFloat(size) * 0.06
        ctx.setFillColor(red: 0.15, green: 0.55, blue: 0.85, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(x: inset, y: inset, width: CGFloat(size) - inset * 2, height: CGFloat(size) - inset * 2))
        let holeSize = CGFloat(size) * 0.14
        let holeOrigin = (CGFloat(size) - holeSize) / 2.0
        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(x: holeOrigin, y: holeOrigin, width: holeSize, height: holeSize))
        return ctx.makeImage()
    }

    private static func makePNGData(from image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    private static func handleMockRequest(
        _ request: URLRequest,
        state: MockSettingsNetworkState,
        navAlbumID: String,
        navAlbumTitle: String,
        navArtist: String,
        navTrackID: String,
        navTrackTitle: String,
        navCoverPNG: Data,
        mbAlbumTitle: String,
        mbTrackTitle: String,
        mbFrontPNG: Data,
        mbDiscPNG: Data
    ) throws -> (HTTPURLResponse, Data) {
        let url = request.url!
        let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!

        if url.host == "musicbrainz.org" {
            state.withLock { $0.mbRequestCount += 1 }
            if url.path.hasPrefix("/ws/2/release-group") {
                let json: [String: Any] = [
                    "release-groups": [
                        [
                            "id": "mb-rg-mock",
                            "title": mbAlbumTitle,
                            "artist-credit": [["name": "MusicBrainz Artist"]]
                        ]
                    ]
                ]
                return (ok, try JSONSerialization.data(withJSONObject: json))
            } else if url.path == "/ws/2/release" {
                let json: [String: Any] = [
                    "releases": [
                        [
                            "id": "mb-rel-mock",
                            "title": mbAlbumTitle,
                            "status": "Official",
                            "date": "2008-05-01",
                            "artist-credit": [["name": "MusicBrainz Artist"]],
                            "release-group": ["id": "mb-rg-mock", "primary-type": "Album"],
                            "media": [["format": "CD", "track-count": 1]]
                        ]
                    ]
                ]
                return (ok, try JSONSerialization.data(withJSONObject: json))
            } else if url.path == "/ws/2/release/mb-rel-mock" {
                let json: [String: Any] = [
                    "id": "mb-rel-mock",
                    "title": mbAlbumTitle,
                    "date": "2008-05-01",
                    "artist-credit": [["name": "MusicBrainz Artist"]],
                    "release-group": ["id": "mb-rg-mock", "primary-type": "Album"],
                    "genres": [["name": "Electronic", "count": 5]],
                    "media": [
                        [
                            "position": 1,
                            "format": "CD",
                            "tracks": [
                                [
                                    "number": "1",
                                    "position": 1,
                                    "title": mbTrackTitle,
                                    "recording": [
                                        "id": "mb-rec-mock",
                                        "title": mbTrackTitle,
                                        "artist-credit": [["name": "MusicBrainz Artist"]]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
                return (ok, try JSONSerialization.data(withJSONObject: json))
            }
        }

        if url.host == "coverartarchive.org" {
            state.withLock { $0.caaRequestCount += 1 }
            if url.path == "/release/mb-rel-mock" {
                let json: [String: Any] = [
                    "images": [
                        [
                            "front": true,
                            "types": ["Front"],
                            "image": "https://coverartarchive.org/img/front.png"
                        ],
                        [
                            "front": false,
                            "types": ["Medium"],
                            "image": "https://coverartarchive.org/img/disc.png"
                        ]
                    ]
                ]
                return (ok, try JSONSerialization.data(withJSONObject: json))
            } else if url.path == "/img/disc.png" {
                return (ok, mbDiscPNG)
            } else if url.path.hasPrefix("/img/front") || url.path.contains("/front") {
                return (ok, mbFrontPNG)
            }
        }

        if url.path.hasSuffix("/rest/getAlbumList2.view") {
            let json: [String: Any] = [
                "subsonic-response": [
                    "status": "ok",
                    "version": "1.16.1",
                    "albumList2": [
                        "album": [
                            [
                                "id": navAlbumID,
                                "name": navAlbumTitle,
                                "artist": navArtist,
                                "year": 2004,
                                "genre": "Jazz",
                                "songCount": 1,
                                "duration": 185,
                                "coverArt": "cov-nav-1"
                            ]
                        ]
                    ]
                ]
            ]
            return (ok, try JSONSerialization.data(withJSONObject: json))
        } else if url.path.hasSuffix("/rest/getArtists.view") {
            let json: [String: Any] = [
                "subsonic-response": [
                    "status": "ok",
                    "version": "1.16.1",
                    "artists": ["index": []]
                ]
            ]
            return (ok, try JSONSerialization.data(withJSONObject: json))
        } else if url.path.hasSuffix("/rest/getAlbum.view") {
            let json: [String: Any] = [
                "subsonic-response": [
                    "status": "ok",
                    "version": "1.16.1",
                    "album": [
                        "id": navAlbumID,
                        "name": navAlbumTitle,
                        "artist": navArtist,
                        "year": 2004,
                        "genre": "Jazz",
                        "songCount": 1,
                        "duration": 185,
                        "coverArt": "cov-nav-1",
                        "song": [
                            [
                                "id": navTrackID,
                                "title": navTrackTitle,
                                "artist": navArtist,
                                "album": navAlbumTitle,
                                "albumId": navAlbumID,
                                "track": 1,
                                "discNumber": 1,
                                "year": 2004,
                                "genre": "Jazz",
                                "duration": 185,
                                "bitDepth": 16,
                                "samplingRate": 44100,
                                "suffix": "flac",
                                "coverArt": "cov-nav-1"
                            ]
                        ]
                    ]
                ]
            ]
            return (ok, try JSONSerialization.data(withJSONObject: json))
        } else if url.path.hasSuffix("/rest/getCoverArt.view") {
            return (ok, navCoverPNG)
        } else if url.path.hasSuffix("/rest/setRating.view") || url.path.hasSuffix("/rest/search3.view") {
            let json: [String: Any] = [
                "subsonic-response": [
                    "status": "ok",
                    "version": "1.16.1"
                ]
            ]
            return (ok, try JSONSerialization.data(withJSONObject: json))
        }

        throw URLError(.fileDoesNotExist)
    }
}

private final class MockSettingsNetworkState: @unchecked Sendable {
    struct Storage {
        var mbRequestCount: Int = 0
        var caaRequestCount: Int = 0
    }

    private let lock = NSLock()
    private var storage = Storage()

    func withLock<R>(_ body: (inout Storage) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
}

private final class MockSettingsURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
