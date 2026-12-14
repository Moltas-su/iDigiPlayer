import Foundation
import SwiftUI

/// A user-created playlist containing tracks from local folders, SMB shares, or Navidrome.
public struct DigitalPlaylist: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var tracks: [DigitalTrack]
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        tracks: [DigitalTrack] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.tracks = tracks
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var totalDuration: TimeInterval {
        tracks.reduce(0) { $0 + max(0, $1.duration) }
    }
}

/// Manages persistent user playlists across local and Navidrome music sources.
@MainActor
public final class PlaylistManager: ObservableObject {
    public static let shared = PlaylistManager()

    @Published public private(set) var playlists: [DigitalPlaylist] = []

    private let storageURL: URL
    private let persistenceQueue = DispatchQueue(label: "com.iDigiPlayer.playlistPersistence", qos: .utility)

    public init(storageURL: URL? = nil) {
        if let storageURL {
            self.storageURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.storageURL = appSupport
                .appendingPathComponent("iDigiPlayer", isDirectory: true)
                .appendingPathComponent("playlists.json")
        }
        loadFromDisk()
    }

    public func playlist(withID id: UUID) -> DigitalPlaylist? {
        playlists.first(where: { $0.id == id })
    }

    @discardableResult
    public func createPlaylist(name: String, initialTracks: [DigitalTrack] = []) -> DigitalPlaylist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? "Playlist \(playlists.count + 1)" : trimmed
        let uniqueInitial = deduplicatedTracks(initialTracks)
        let now = Date()
        let playlist = DigitalPlaylist(
            name: resolvedName,
            tracks: uniqueInitial,
            createdAt: now,
            updatedAt: now
        )
        playlists.append(playlist)
        scheduleSave()
        return playlist
    }

    public func renamePlaylist(id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[idx].name = trimmed
        playlists[idx].updatedAt = Date()
        scheduleSave()
    }

    public func deletePlaylist(id: UUID) {
        let before = playlists.count
        playlists.removeAll { $0.id == id }
        if playlists.count != before {
            scheduleSave()
        }
    }

    public func addTracks(_ tracks: [DigitalTrack], toPlaylistID id: UUID) {
        guard !tracks.isEmpty, let idx = playlists.firstIndex(where: { $0.id == id }) else { return }
        var existingIDs = Set(playlists[idx].tracks.map(\.id))
        var appended = false
        for track in tracks where existingIDs.insert(track.id).inserted {
            playlists[idx].tracks.append(track)
            appended = true
        }
        if appended {
            playlists[idx].updatedAt = Date()
            scheduleSave()
        }
    }

    public func removeTrack(at index: Int, fromPlaylistID id: UUID) {
        guard let idx = playlists.firstIndex(where: { $0.id == id }),
              playlists[idx].tracks.indices.contains(index)
        else { return }
        playlists[idx].tracks.remove(at: index)
        playlists[idx].updatedAt = Date()
        scheduleSave()
    }

    public func moveTracks(from source: IndexSet, to destination: Int, inPlaylistID id: UUID) {
        guard let idx = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[idx].tracks.move(fromOffsets: source, toOffset: destination)
        playlists[idx].updatedAt = Date()
        scheduleSave()
    }

    private func deduplicatedTracks(_ tracks: [DigitalTrack]) -> [DigitalTrack] {
        var seen = Set<String>()
        return tracks.filter { seen.insert($0.id).inserted }
    }

    private func loadFromDisk() {
        guard FileManager.default.fileExists(atPath: storageURL.path),
              let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([DigitalPlaylist].self, from: data)
        else {
            return
        }
        playlists = decoded
    }

    private func scheduleSave() {
        let snapshot = playlists
        let targetURL = storageURL
        persistenceQueue.async {
            let dir = targetURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(snapshot) {
                try? data.write(to: targetURL, options: .atomic)
            }
        }
    }
}
