import SwiftUI
import AppKit

/// Progressively gathers both square album cover thumbnails and circular CD disc scans
/// across the user's local, Navidrome, and Audio CD libraries for rainfall backgrounds.
@MainActor
final class VisualizerLibraryArtworkPool: ObservableObject {
    @Published private(set) var covers: [CGImage] = []
    @Published private(set) var discs: [CGImage] = []
    @Published private(set) var version: Int = 0

    private var seenCoverKeys: Set<String> = []
    private var seenDiscKeys: Set<String> = []
    private var loadTask: Task<Void, Never>?

    isolated deinit {
        loadTask?.cancel()
    }

    func clear() {
        loadTask?.cancel()
        loadTask = nil
        seenCoverKeys.removeAll()
        seenDiscKeys.removeAll()
        covers.removeAll()
        discs.removeAll()
        version &+= 1
    }

    func startLoading(
        localLibrary: LocalMusicLibraryManager,
        navidromeManager: NavidromeServerManager,
        detector: AudioCDDetector
    ) {
        loadTask?.cancel()
        seenCoverKeys.removeAll()
        seenDiscKeys.removeAll()
        covers.removeAll(keepingCapacity: true)
        discs.removeAll(keepingCapacity: true)

        var immediateCovers: [CGImage] = []
        var immediateDiscs: [CGImage] = []

        func appendCoverIfNew(_ cg: CGImage?, key: String) {
            guard let cg, seenCoverKeys.insert(key).inserted else { return }
            immediateCovers.append(cg)
        }

        func appendDiscIfNew(_ cg: CGImage?, key: String) {
            guard let cg,
                  let masked = VisualizerArtworkProcessor.maskDiscToCircle(cg),
                  seenDiscKeys.insert(key).inserted else { return }
            immediateDiscs.append(masked)
        }

        if let cdFront = detector.albumFrontCover,
           let cg = cdFront.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            appendCoverIfNew(cg, key: "cd:active-front")
        }
        if let cdDisc = detector.discArtwork,
           let cg = cdDisc.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            appendDiscIfNew(cg, key: "cd:active-disc")
        }

        for (id, img) in localLibrary.customDiscImages {
            appendDiscIfNew(img.cgImage(forProposedRect: nil, context: nil, hints: nil), key: "local-disc:\(id)")
        }
        for (id, img) in navidromeManager.albumDiscImages {
            appendDiscIfNew(img.cgImage(forProposedRect: nil, context: nil, hints: nil), key: "nav-disc:\(id)")
        }

        enum PendingCoverSource: Sendable {
            case local(album: DigitalAlbum, artworkURL: URL?)
            case navidrome(albumID: String, coverArtID: String?)
        }

        var pending: [PendingCoverSource] = []
        let localAlbums = localLibrary.albums
        let navAlbums = navidromeManager.albums

        for album in localAlbums {
            let key = "local:\(album.id)"
            if let mem = localLibrary.customFrontCovers[album.id],
               let cg = mem.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                appendCoverIfNew(cg, key: key)
                continue
            }
            let artURL = album.localArtworkURL ?? album.tracks.first?.localArtworkURL
            let smallCacheKey = "local|\(album.id)|\(artURL?.path ?? "")|128"
            let largeCacheKey = "local|\(album.id)|\(artURL?.path ?? "")|480"
            if let cached = ThumbnailImageCache.shared.image(for: largeCacheKey) ?? ThumbnailImageCache.shared.image(for: smallCacheKey),
               let cg = cached.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                appendCoverIfNew(cg, key: key)
                continue
            }
            pending.append(.local(album: album, artworkURL: artURL))
        }

        for album in navAlbums {
            let key = "nav:\(album.id)"
            if let mem = navidromeManager.albumFrontCovers[album.id],
               let cg = mem.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                appendCoverIfNew(cg, key: key)
                continue
            }
            let cacheKey = navidromeManager.thumbnailCacheKey(albumID: album.id, coverArtID: album.coverArtID)
            if let cached = ThumbnailImageCache.shared.image(for: cacheKey),
               let cg = cached.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                appendCoverIfNew(cg, key: key)
                continue
            }
            pending.append(.navidrome(albumID: album.id, coverArtID: album.coverArtID))
        }

        if !immediateCovers.isEmpty || !immediateDiscs.isEmpty {
            covers = immediateCovers.shuffled()
            discs = immediateDiscs.shuffled()
            version &+= 1
        }

        pending.shuffle()
        let maxTotalCovers = 140
        let maxTotalDiscs = 120

        loadTask = Task { @MainActor [weak self, weak navidromeManager] in
            guard let self else { return }
            var stagedCovers: [CGImage] = []
            var stagedDiscs: [CGImage] = []

            @MainActor
            func flushStaged() {
                guard !stagedCovers.isEmpty || !stagedDiscs.isEmpty else { return }
                if !stagedCovers.isEmpty {
                    self.covers.append(contentsOf: stagedCovers)
                    stagedCovers.removeAll(keepingCapacity: true)
                }
                if !stagedDiscs.isEmpty {
                    self.discs.append(contentsOf: stagedDiscs)
                    stagedDiscs.removeAll(keepingCapacity: true)
                }
                self.version &+= 1
            }

            // First pass: scan archived CD disc scans & covers across both Albums and AudioCDs archives.
            let albumsDir = MetadataArchiveStore.shared.albumsDirectory
            let cdDir = MetadataArchiveStore.shared.audioCDsDirectory
            let archivedMedia = await Task.detached(priority: .utility) { () -> (discs: [(String, CGImage)], cdCovers: [(String, CGImage)]) in
                let fm = FileManager.default
                var foundDiscs: [(String, CGImage)] = []
                var foundCDCovers: [(String, CGImage)] = []

                if let cdFolders = try? fm.contentsOfDirectory(at: cdDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    for folder in cdFolders.shuffled().prefix(60) {
                        guard !Task.isCancelled else { break }
                        let name = folder.lastPathComponent
                        if let rawDisc = MetadataArchiveStore.loadThumbnail(from: folder.appendingPathComponent("disc.png"), maxPixelSize: 180),
                           let maskedDisc = VisualizerArtworkProcessor.maskDiscToCircle(rawDisc) {
                            foundDiscs.append(("archive-cd-disc:\(name)", maskedDisc))
                        }
                        if let coverCG = MetadataArchiveStore.loadThumbnail(from: folder.appendingPathComponent("cover.png"), maxPixelSize: 180) {
                            foundCDCovers.append(("archive-cd-cover:\(name)", coverCG))
                        }
                    }
                }

                if let albumFolders = try? fm.contentsOfDirectory(at: albumsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    for folder in albumFolders.shuffled() {
                        guard !Task.isCancelled, foundDiscs.count < maxTotalDiscs else { break }
                        let discURL = folder.appendingPathComponent("disc.png")
                        if fm.fileExists(atPath: discURL.path),
                           let rawDisc = MetadataArchiveStore.loadThumbnail(from: discURL, maxPixelSize: 180),
                           let maskedDisc = VisualizerArtworkProcessor.maskDiscToCircle(rawDisc) {
                            foundDiscs.append(("archive-album-disc:\(folder.lastPathComponent)", maskedDisc))
                        }
                    }
                }

                return (foundDiscs, foundCDCovers)
            }.value

            guard !Task.isCancelled else { return }
            for (key, cg) in archivedMedia.discs where (self.discs.count + stagedDiscs.count) < maxTotalDiscs {
                if self.seenDiscKeys.insert(key).inserted {
                    stagedDiscs.append(cg)
                }
            }
            for (key, cg) in archivedMedia.cdCovers where (self.covers.count + stagedCovers.count) < maxTotalCovers {
                if self.seenCoverKeys.insert(key).inserted {
                    stagedCovers.append(cg)
                }
            }
            flushStaged()

            // Second pass: local files and disk-archived album covers.
            var remoteQueue: [(albumID: String, coverArtID: String?)] = []
            for item in pending {
                guard !Task.isCancelled, (self.covers.count + stagedCovers.count) < maxTotalCovers else { break }
                switch item {
                case .local(let album, let artworkURL):
                    let key = "local:\(album.id)"
                    guard !self.seenCoverKeys.contains(key) else { continue }
                    let cg = await Task.detached(priority: .utility) { () -> CGImage? in
                        if let archived = MetadataArchiveStore.shared.loadDigitalAlbumFrontCover(for: album, maxPixelSize: 180) {
                            return archived
                        }
                        guard !Task.isCancelled, let artworkURL else { return nil }
                        return MetadataArchiveStore.loadThumbnail(from: artworkURL, maxPixelSize: 180)
                    }.value
                    guard !Task.isCancelled else { break }
                    if let cg, self.seenCoverKeys.insert(key).inserted {
                        stagedCovers.append(cg)
                        if stagedCovers.count >= 6 { flushStaged() }
                    }
                case .navidrome(let albumID, let coverArtID):
                    remoteQueue.append((albumID, coverArtID))
                }
            }
            flushStaged()

            // Third pass: Navidrome covers in small bounded batches so server & disk stay responsive.
            var index = 0
            while index < remoteQueue.count,
                  !Task.isCancelled,
                  (self.covers.count + stagedCovers.count) < maxTotalCovers {
                let end = min(remoteQueue.count, index + 3)
                let slice = Array(remoteQueue[index..<end])
                index = end

                for entry in slice {
                    guard !Task.isCancelled,
                          (self.covers.count + stagedCovers.count) < maxTotalCovers,
                          let nav = navidromeManager else { break }
                    let key = "nav:\(entry.albumID)"
                    guard !self.seenCoverKeys.contains(key) else { continue }
                    if let img = await nav.thumbnailImage(albumID: entry.albumID, coverArtID: entry.coverArtID),
                       let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
                       self.seenCoverKeys.insert(key).inserted {
                        stagedCovers.append(cg)
                    }
                }
                flushStaged()
            }
        }
    }
}
