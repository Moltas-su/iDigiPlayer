import Foundation

/// Represents a single audio track on an optical Audio CD (CD-DA) or simulated audio source.
public struct AudioCDTrack: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let trackNumber: Int
    public let title: String
    public let fileURL: URL
    public let duration: TimeInterval
    public let startSector: Int
    public let sectorCount: Int
    public let hasPreEmphasis: Bool
    public let sessionNumber: Int

    public init(
        id: UUID = UUID(),
        trackNumber: Int,
        title: String,
        fileURL: URL,
        duration: TimeInterval,
        startSector: Int = 0,
        sectorCount: Int = 0,
        hasPreEmphasis: Bool = false,
        sessionNumber: Int = 1
    ) {
        self.id = id
        self.trackNumber = trackNumber
        self.title = title
        self.fileURL = fileURL
        self.duration = duration
        self.startSector = startSector
        self.sectorCount = sectorCount
        self.hasPreEmphasis = hasPreEmphasis
        self.sessionNumber = sessionNumber
    }

    /// Human-readable duration in mm:ss format.
    public var formattedDuration: String {
        guard duration > 0, !duration.isNaN, !duration.isInfinite else {
            return "--:--"
        }
        let totalSeconds = Int(duration.rounded())
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}
