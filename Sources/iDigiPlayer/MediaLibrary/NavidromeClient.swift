import Foundation
import CryptoKit

public enum NavidromeError: LocalizedError, Equatable, Sendable {
    case invalidServerURL
    case missingCredentials
    case httpError(statusCode: Int)
    case subsonicAPIError(code: Int, message: String)
    case malformedResponse

    public var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return "Invalid Navidrome server URL."
        case .missingCredentials:
            return "Missing saved Navidrome password."
        case .httpError(let code):
            return "Navidrome HTTP error \(code)."
        case .subsonicAPIError(let code, let message):
            return "Navidrome API error (\(code)): \(message)"
        case .malformedResponse:
            return "Unexpected response payload from Navidrome server."
        }
    }
}

public enum NavidromeAlbumListType: String, Sendable {
    case newest = "newest"
    case recent = "recent"
    case frequent = "frequent"
    case random = "random"
    case alphabeticalByName = "alphabeticalByName"
    case alphabeticalByArtist = "alphabeticalByArtist"
    case starred = "starred"
    case byYear = "byYear"
    case byGenre = "byGenre"
}

public enum SubsonicAuthTokenGenerator {
    public static func makeToken(password: String, customSalt: String? = nil) -> (token: String, salt: String) {
        let salt: String
        if let customSalt, !customSalt.isEmpty {
            salt = customSalt
        } else {
            var randomBytes = [UInt8](repeating: 0, count: 8)
            for i in randomBytes.indices {
                randomBytes[i] = UInt8.random(in: 0...255)
            }
            salt = randomBytes.map { String(format: "%02x", $0) }.joined()
        }
        let combined = Data((password + salt).utf8)
        let digest = Insecure.MD5.hash(data: combined)
        let token = digest.map { String(format: "%02x", $0) }.joined()
        return (token, salt)
    }
}

public actor NavidromeClient {
    public static let apiVersion = "1.16.1"
    public static let clientIdentifier = "iDigiPlayer"

    public private(set) var config: NavidromeServerConfig
    private var passwordOverride: String?
    private let session: URLSession
    private let artCacheDir: URL
    private let memoryArtCache = NSCache<NSString, NSData>()

    public init(
        config: NavidromeServerConfig,
        passwordOverride: String? = nil,
        session: URLSession? = nil,
        artCacheDirectory: URL? = nil
    ) {
        self.config = config
        self.passwordOverride = passwordOverride ?? NavidromeCredentialStore.loadPassword(forServerID: config.id)

        if let session {
            self.session = session
        } else {
            let urlConfig = URLSessionConfiguration.default
            urlConfig.timeoutIntervalForRequest = 15.0
            urlConfig.timeoutIntervalForResource = 120.0
            urlConfig.httpMaximumConnectionsPerHost = 6
            urlConfig.httpAdditionalHeaders = [
                "User-Agent": "iDigiPlayer/1.0 (macOS; OpenSubsonic)",
                "Accept": "application/json"
            ]
            self.session = URLSession(configuration: urlConfig)
        }

        if let artCacheDirectory {
            self.artCacheDir = artCacheDirectory
        } else {
            let baseCaches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.artCacheDir = baseCaches.appendingPathComponent("com.iDigiPlayer.NavidromeArtCache", isDirectory: true)
        }
        self.memoryArtCache.totalCostLimit = 64 * 1024 * 1024
    }

    public func updateConfig(_ newConfig: NavidromeServerConfig, passwordOverride: String? = nil) {
        let identityChanged = config.id != newConfig.id || config.baseURL != newConfig.baseURL || config.username != newConfig.username
        self.config = newConfig
        if let passwordOverride {
            self.passwordOverride = passwordOverride
        } else if identityChanged {
            self.passwordOverride = NavidromeCredentialStore.loadPassword(forServerID: newConfig.id)
        }
    }

    /// Playback never queues behind catalog parsing or artwork disk I/O on this actor.
    public func makePlaybackClient() -> NavidromeClient {
        NavidromeClient(config: config, passwordOverride: passwordOverride ?? "", session: session)
    }

    private func resolvePassword() throws -> String {
        if let override = passwordOverride, !override.isEmpty {
            return override
        }
        throw NavidromeError.missingCredentials
    }

    public func buildEndpointURL(
        endpoint: String,
        extraQueryItems: [URLQueryItem] = [],
        customSalt: String? = nil
    ) throws -> URL {
        let password = try resolvePassword()
        let auth = SubsonicAuthTokenGenerator.makeToken(password: password, customSalt: customSalt)

        let cleanEndpoint = endpoint.hasSuffix(".view") ? endpoint : "\(endpoint).view"
        let endpointURL = config.baseURL
            .appendingPathComponent("rest")
            .appendingPathComponent(cleanEndpoint)

        guard var components = URLComponents(url: endpointURL, resolvingAgainstBaseURL: false) else {
            throw NavidromeError.invalidServerURL
        }

        var items: [URLQueryItem] = [
            URLQueryItem(name: "u", value: config.username),
            URLQueryItem(name: "t", value: auth.token),
            URLQueryItem(name: "s", value: auth.salt),
            URLQueryItem(name: "v", value: Self.apiVersion),
            URLQueryItem(name: "c", value: Self.clientIdentifier),
            URLQueryItem(name: "f", value: "json")
        ]
        items.append(contentsOf: extraQueryItems)
        components.queryItems = items

        guard let finalURL = components.url else {
            throw NavidromeError.invalidServerURL
        }
        return finalURL
    }

    public func streamURL(
        forTrackID trackID: String,
        format: NavidromeStreamFormat? = nil,
        maxBitRateKbps: Int? = nil
    ) throws -> URL {
        let activeFormat = format ?? config.streamFormat
        let activeBitRate = maxBitRateKbps ?? config.maxBitRateKbps

        var params: [URLQueryItem] = [
            URLQueryItem(name: "id", value: trackID),
            URLQueryItem(name: "format", value: activeFormat.rawValue)
        ]
        if activeFormat != .raw && activeBitRate > 0 {
            params.append(URLQueryItem(name: "maxBitRate", value: String(activeBitRate)))
        }
        if activeFormat != .raw {
            params.append(URLQueryItem(name: "estimateContentLength", value: "true"))
        }
        return try buildEndpointURL(endpoint: "stream", extraQueryItems: params)
    }

    public func coverArtURL(forCoverArtID coverArtID: String, size: Int = 600) throws -> URL {
        return try buildEndpointURL(
            endpoint: "getCoverArt",
            extraQueryItems: [
                URLQueryItem(name: "id", value: coverArtID),
                URLQueryItem(name: "size", value: String(size))
            ]
        )
    }

    public func ping() async throws -> (serverVersion: String, isOpenSubsonic: Bool) {
        let root = try await performSubsonicRequest(endpoint: "ping")
        let version = (root["serverVersion"] as? String) ?? (root["version"] as? String) ?? "Unknown"
        let isOpen = (root["openSubsonic"] as? Bool) ?? false
        return (version, isOpen)
    }

    public func getAlbumList2(
        type: NavidromeAlbumListType = .alphabeticalByName,
        size: Int = 500,
        offset: Int = 0,
        fromYear: Int? = nil,
        toYear: Int? = nil,
        genre: String? = nil
    ) async throws -> [DigitalAlbum] {
        let clampedSize = max(1, min(500, size))
        var params: [URLQueryItem] = [
            URLQueryItem(name: "type", value: type.rawValue),
            URLQueryItem(name: "size", value: String(clampedSize)),
            URLQueryItem(name: "offset", value: String(max(0, offset)))
        ]
        if let fromYear { params.append(URLQueryItem(name: "fromYear", value: String(fromYear))) }
        if let toYear { params.append(URLQueryItem(name: "toYear", value: String(toYear))) }
        if let genre { params.append(URLQueryItem(name: "genre", value: genre)) }

        let root = try await performSubsonicRequest(endpoint: "getAlbumList2", queryItems: params)
        guard let albumList2 = root["albumList2"] as? [String: Any],
              let rawAlbums = albumList2["album"] as? [[String: Any]]
        else {
            return []
        }

        return rawAlbums.compactMap { parseAlbumSummary($0) }
    }

    public func fetchEntireAlbumCatalog() async throws -> [DigitalAlbum] {
        let pageSize = 500
        var offset = 0
        var allAlbums: [DigitalAlbum] = []

        while !Task.isCancelled {
            let page = try await getAlbumList2(type: .alphabeticalByName, size: pageSize, offset: offset)
            allAlbums.append(contentsOf: page)
            if page.count < pageSize {
                break
            }
            offset += pageSize
        }
        return allAlbums
    }

    public func getAlbum(id: String, enrichWithMusicBrainz: Bool = false) async throws -> DigitalAlbum {
        let root = try await performSubsonicRequest(
            endpoint: "getAlbum",
            queryItems: [URLQueryItem(name: "id", value: id)]
        )
        guard let albumDict = root["album"] as? [String: Any],
              var album = parseAlbumSummary(albumDict)
        else {
            throw NavidromeError.malformedResponse
        }

        if let rawSongs = albumDict["song"] as? [[String: Any]] {
            let tracks = rawSongs
                .compactMap { parseTrack($0, defaultAlbumTitle: album.title, defaultAlbumID: album.id) }
                .sorted {
                    if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
                    return $0.trackNumber < $1.trackNumber
                }
            album.tracks = tracks
        }

        if enrichWithMusicBrainz {
            let mbResult = await CDOnlineArtworkService.shared.resolveMetadataAndArtwork(for: album)
            album = album.applyingMusicBrainzOverlay(mbResult)
        }
        return album
    }

    public func getArtists() async throws -> [DigitalArtist] {
        let root = try await performSubsonicRequest(endpoint: "getArtists")
        guard let artistsContainer = root["artists"] as? [String: Any],
              let indexArray = artistsContainer["index"] as? [[String: Any]]
        else {
            return []
        }

        var result: [DigitalArtist] = []
        for idxEntry in indexArray {
            guard let artistList = idxEntry["artist"] as? [[String: Any]] else { continue }
            for raw in artistList {
                if let id = stringValue(raw["id"]),
                   let name = raw["name"] as? String {
                    let count = intValue(raw["albumCount"]) ?? 0
                    let coverArt = stringValue(raw["coverArt"])
                    result.append(
                        DigitalArtist(
                            id: id,
                            name: name,
                            albumCount: count,
                            coverArtID: coverArt,
                            source: .navidrome(serverID: config.id)
                        )
                    )
                }
            }
        }
        return result
    }

    public func search3(
        query: String,
        artistCount: Int = 20,
        albumCount: Int = 50,
        songCount: Int = 100,
        artistOffset: Int = 0,
        albumOffset: Int = 0,
        songOffset: Int = 0
    ) async throws -> (artists: [DigitalArtist], albums: [DigitalAlbum], tracks: [DigitalTrack]) {
        var params: [URLQueryItem] = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "artistCount", value: String(artistCount)),
            URLQueryItem(name: "albumCount", value: String(albumCount)),
            URLQueryItem(name: "songCount", value: String(songCount))
        ]
        if artistOffset > 0 { params.append(URLQueryItem(name: "artistOffset", value: String(artistOffset))) }
        if albumOffset > 0 { params.append(URLQueryItem(name: "albumOffset", value: String(albumOffset))) }
        if songOffset > 0 { params.append(URLQueryItem(name: "songOffset", value: String(songOffset))) }

        let root = try await performSubsonicRequest(endpoint: "search3", queryItems: params)

        guard let searchResult = root["searchResult3"] as? [String: Any] else {
            return ([], [], [])
        }

        let rawArtists = (searchResult["artist"] as? [[String: Any]]) ?? []
        let rawAlbums = (searchResult["album"] as? [[String: Any]]) ?? []
        let rawSongs = (searchResult["song"] as? [[String: Any]]) ?? []

        let artists: [DigitalArtist] = rawArtists.compactMap { raw in
            guard let id = stringValue(raw["id"]), let name = raw["name"] as? String else { return nil }
            return DigitalArtist(
                id: id,
                name: name,
                albumCount: intValue(raw["albumCount"]) ?? 0,
                coverArtID: stringValue(raw["coverArt"]),
                source: .navidrome(serverID: config.id)
            )
        }
        let albums = rawAlbums.compactMap { parseAlbumSummary($0) }
        let tracks = rawSongs.compactMap { parseTrack($0, defaultAlbumTitle: nil, defaultAlbumID: nil) }

        return (artists, albums, tracks)
    }

    /// Pages through OpenSubsonic's empty-query `search3` endpoint to retrieve song-level
    /// metadata, star ratings, play counts, and last-played timestamps across the server library.
    public func fetchEntireSongCatalog(maxSongs: Int = 25_000) async throws -> [DigitalTrack] {
        let pageSize = 500
        var offset = 0
        var allTracks: [DigitalTrack] = []
        var seenIDs = Set<String>()

        while !Task.isCancelled && allTracks.count < maxSongs {
            let result = try await search3(
                query: "",
                artistCount: 0,
                albumCount: 0,
                songCount: pageSize,
                songOffset: offset
            )
            let page = result.tracks
            if page.isEmpty { break }

            var addedInPage = 0
            for track in page where seenIDs.insert(track.id).inserted {
                allTracks.append(track)
                addedInPage += 1
            }
            if page.count < pageSize || addedInPage == 0 {
                break
            }
            offset += pageSize
        }
        return allTracks
    }

    public func getSong(id: String) async throws -> DigitalTrack {
        let root = try await performSubsonicRequest(
            endpoint: "getSong",
            queryItems: [URLQueryItem(name: "id", value: id)]
        )
        guard let songDict = root["song"] as? [String: Any],
              let track = parseTrack(songDict, defaultAlbumTitle: nil, defaultAlbumID: nil)
        else {
            throw NavidromeError.malformedResponse
        }
        return track
    }

    /// Sets the 1–5 star rating (or 0 to clear) for a song, album, or artist on Navidrome.
    public func setRating(id: String, rating: Int) async throws {
        let clamped = max(0, min(5, rating))
        _ = try await performSubsonicRequest(
            endpoint: "setRating",
            queryItems: [
                URLQueryItem(name: "id", value: id),
                URLQueryItem(name: "rating", value: String(clamped))
            ]
        )
    }

    public func setStarred(id: String, isStarred: Bool, isAlbum: Bool = false) async throws {
        let paramName = isAlbum ? "albumId" : "id"
        _ = try await performSubsonicRequest(
            endpoint: isStarred ? "star" : "unstar",
            queryItems: [URLQueryItem(name: paramName, value: id)]
        )
    }

    public func getStarred2() async throws -> (artists: [DigitalArtist], albums: [DigitalAlbum], tracks: [DigitalTrack]) {
        let root = try await performSubsonicRequest(endpoint: "getStarred2")
        guard let starred = root["starred2"] as? [String: Any] else {
            return ([], [], [])
        }
        let rawArtists = (starred["artist"] as? [[String: Any]]) ?? []
        let rawAlbums = (starred["album"] as? [[String: Any]]) ?? []
        let rawSongs = (starred["song"] as? [[String: Any]]) ?? []

        let artists: [DigitalArtist] = rawArtists.compactMap { raw in
            guard let id = stringValue(raw["id"]), let name = raw["name"] as? String else { return nil }
            return DigitalArtist(
                id: id,
                name: name,
                albumCount: intValue(raw["albumCount"]) ?? 0,
                coverArtID: stringValue(raw["coverArt"]),
                source: .navidrome(serverID: config.id)
            )
        }
        let albums = rawAlbums.compactMap { parseAlbumSummary($0) }
        let tracks = rawSongs.compactMap { parseTrack($0, defaultAlbumTitle: nil, defaultAlbumID: nil) }
        return (artists, albums, tracks)
    }

    public func scrobble(trackID: String, submission: Bool, time: Date = Date()) async throws {
        let timestampMs = Int64(time.timeIntervalSince1970 * 1000.0)
        _ = try await performSubsonicRequest(
            endpoint: "scrobble",
            queryItems: [
                URLQueryItem(name: "id", value: trackID),
                URLQueryItem(name: "submission", value: submission ? "true" : "false"),
                URLQueryItem(name: "time", value: String(timestampMs))
            ]
        )
    }

    public func fetchCoverArtData(coverArtID: String, size: Int = 600, cacheToDisk: Bool = true) async throws -> Data {
        let cacheKey = "\(config.id.uuidString)_\(coverArtID)_\(size)"
        if let memData = memoryArtCache.object(forKey: cacheKey as NSString) {
            return Data(referencing: memData)
        }

        let safeFilename = cacheKey.replacingOccurrences(of: "/", with: "_") + ".img"
        let diskURL = artCacheDir.appendingPathComponent(safeFilename)
        if cacheToDisk, let diskData = try? Data(contentsOf: diskURL), !diskData.isEmpty {
            memoryArtCache.setObject(diskData as NSData, forKey: cacheKey as NSString, cost: diskData.count)
            return diskData
        }

        let url = try coverArtURL(forCoverArtID: coverArtID, size: size)
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, !data.isEmpty else {
            throw NavidromeError.httpError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? -1)
        }

        memoryArtCache.setObject(data as NSData, forKey: cacheKey as NSString, cost: data.count)
        if cacheToDisk {
            try? FileManager.default.createDirectory(at: artCacheDir, withIntermediateDirectories: true)
            try? data.write(to: diskURL, options: .atomic)
        }
        return data
    }

    public func clearDiskArtCache() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: artCacheDir, includingPropertiesForKeys: nil) else {
            return
        }
        for fileURL in files where fileURL.pathExtension == "img" {
            try? fm.removeItem(at: fileURL)
        }
    }

    public func clearMemoryArtCache() {
        memoryArtCache.removeAllObjects()
    }

    private func performSubsonicRequest(
        endpoint: String,
        queryItems: [URLQueryItem] = []
    ) async throws -> [String: Any] {
        let url = try buildEndpointURL(endpoint: endpoint, extraQueryItems: queryItems)
        let (data, response) = try await session.data(from: url)

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NavidromeError.httpError(statusCode: http.statusCode)
        }

        guard let topLevel = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let subsonicResp = topLevel["subsonic-response"] as? [String: Any]
        else {
            throw NavidromeError.malformedResponse
        }

        let status = (subsonicResp["status"] as? String) ?? "failed"
        if status != "ok" {
            let errObj = subsonicResp["error"] as? [String: Any]
            let code = intValue(errObj?["code"]) ?? 0
            let message = (errObj?["message"] as? String) ?? "Unknown Subsonic error."
            throw NavidromeError.subsonicAPIError(code: code, message: message)
        }

        return subsonicResp
    }

    private func parseAlbumSummary(_ dict: [String: Any]) -> DigitalAlbum? {
        guard let id = stringValue(dict["id"]) else { return nil }
        let title = (dict["name"] as? String) ?? (dict["title"] as? String) ?? "Unknown Album"
        let artist = (dict["artist"] as? String) ?? (dict["albumArtist"] as? String) ?? "Unknown Artist"
        let artistID = stringValue(dict["artistId"])
        let year = intValue(dict["year"])
        let genre = dict["genre"] as? String
        let songCount = intValue(dict["songCount"]) ?? 0
        let duration = doubleValue(dict["duration"]) ?? 0.0
        let coverArt = stringValue(dict["coverArt"])
        let musicBrainzID = stringValue(dict["musicBrainzId"])
        let userRating = max(0, min(5, intValue(dict["userRating"]) ?? 0))
        let playCount = max(0, intValue(dict["playCount"]) ?? 0)
        let lastPlayed = dateValue(dict["played"]) ?? dateValue(dict["lastPlayed"])
        let addedAt = dateValue(dict["created"])
        let isStarred = isPresentNonEmptyDateOrBool(dict["starred"])

        return DigitalAlbum(
            id: id,
            title: title,
            artist: artist,
            artistID: artistID,
            year: year,
            genre: genre,
            trackCount: songCount,
            duration: duration,
            coverArtID: coverArt,
            musicBrainzID: musicBrainzID,
            userRating: userRating,
            playCount: playCount,
            lastPlayed: lastPlayed,
            isStarred: isStarred,
            addedAt: addedAt,
            source: .navidrome(serverID: config.id)
        )
    }

    private func parseTrack(
        _ dict: [String: Any],
        defaultAlbumTitle: String?,
        defaultAlbumID: String?
    ) -> DigitalTrack? {
        guard let id = stringValue(dict["id"]) else { return nil }
        let title = (dict["title"] as? String) ?? "Untitled Track"
        let artist = (dict["artist"] as? String) ?? "Unknown Artist"
        let album = (dict["album"] as? String) ?? defaultAlbumTitle ?? "Unknown Album"
        let albumID = stringValue(dict["albumId"]) ?? defaultAlbumID ?? "unknown_album"
        let artistID = stringValue(dict["artistId"])
        let trackNum = intValue(dict["track"]) ?? 1
        let discNum = intValue(dict["discNumber"]) ?? 1
        let year = intValue(dict["year"])
        let genre = dict["genre"] as? String
        let duration = doubleValue(dict["duration"]) ?? 0.0
        let bitRate = intValue(dict["bitRate"])
        let sampleRate = intValue(dict["samplingRate"])
        let bitDepth = intValue(dict["bitDepth"])
        let channelCount = intValue(dict["channelCount"]) ?? 2
        let suffix = (dict["suffix"] as? String) ?? "flac"
        let size = int64Value(dict["size"])
        let coverArt = stringValue(dict["coverArt"])
        let musicBrainzID = stringValue(dict["musicBrainzId"])
        let userRating = max(0, min(5, intValue(dict["userRating"]) ?? 0))
        let playCount = max(0, intValue(dict["playCount"]) ?? 0)
        let lastPlayed = dateValue(dict["played"]) ?? dateValue(dict["lastPlayed"])
        let addedAt = dateValue(dict["created"])
        let isStarred = isPresentNonEmptyDateOrBool(dict["starred"])

        var rgTrack: Double?
        var rgAlbum: Double?
        if let rgDict = dict["replayGain"] as? [String: Any] {
            rgTrack = doubleValue(rgDict["trackGain"])
            rgAlbum = doubleValue(rgDict["albumGain"])
        }

        return DigitalTrack(
            id: id,
            title: title,
            artist: artist,
            album: album,
            albumArtist: (dict["albumArtist"] as? String) ?? artist,
            albumID: albumID,
            artistID: artistID,
            trackNumber: trackNum,
            discNumber: discNum,
            year: year,
            genre: genre,
            duration: duration,
            bitrateKbps: bitRate,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channelCount: channelCount,
            fileExtension: suffix,
            fileSize: size,
            coverArtID: coverArt,
            replayGainTrackDB: rgTrack,
            replayGainAlbumDB: rgAlbum,
            musicBrainzID: musicBrainzID,
            userRating: userRating,
            playCount: playCount,
            lastPlayed: lastPlayed,
            isStarred: isStarred,
            addedAt: addedAt,
            source: .navidrome(serverID: config.id)
        )
    }

    private func dateValue(_ any: Any?) -> Date? {
        guard let str = any as? String, !str.isEmpty else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(str))
            ?? (try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(str))
    }

    private func isPresentNonEmptyDateOrBool(_ any: Any?) -> Bool {
        if let b = any as? Bool { return b }
        if let s = any as? String { return !s.isEmpty }
        return false
    }

    private func stringValue(_ any: Any?) -> String? {
        if let str = any as? String { return str }
        if let num = any as? Int { return String(num) }
        if let num64 = any as? Int64 { return String(num64) }
        return nil
    }

    private func intValue(_ any: Any?) -> Int? {
        if let i = any as? Int { return i }
        if let d = any as? Double { return Int(d) }
        if let s = any as? String { return Int(s) }
        return nil
    }

    private func int64Value(_ any: Any?) -> Int64? {
        if let i = any as? Int64 { return i }
        if let i = any as? Int { return Int64(i) }
        if let s = any as? String { return Int64(s) }
        return nil
    }

    private func doubleValue(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String { return Double(s) }
        return nil
    }
}
