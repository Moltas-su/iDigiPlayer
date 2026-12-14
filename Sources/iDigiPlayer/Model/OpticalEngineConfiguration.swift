import Foundation

/// Three-tier optical audio ingestion and caching architecture modes.
public enum OpticalEngineMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case standard = "standard"
    case hiFi = "hiFi"
    case ultraHiFi = "ultraHiFi"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .standard:
            return "Standard — Live Disc Stream"
        case .hiFi:
            return "Hi-Fi — Silent Background RAM Cache"
        case .ultraHiFi:
            return "Ultra Hi-Fi — Max-Speed Background RAM Cache"
        }
    }

    public var shortTitle: String {
        switch self {
        case .standard:
            return "Standard"
        case .hiFi:
            return "Hi-Fi"
        case .ultraHiFi:
            return "Ultra Hi-Fi"
        }
    }

    public var summaryDescription: String {
        switch self {
        case .standard:
            return "Streams directly from the optical disc using an 8-second anti-skip ring buffer. Minimal Unified Memory footprint (~2 MB), but the drive remains spinning throughout playback."
        case .hiFi:
            return "Starts playback immediately (< 0.35s) while a single-laser background reader quietly caches 100% of the CD into Unified Memory at ~10x speed. Once cached (~3–5 min), the drive spins down to 0 RPM (0 dB)."
        case .ultraHiFi:
            return "Starts playback immediately while using uncapped maximum optical drive speed (kCDSpeedMax) to rip the entire CD into Unified Memory (~650–750 MB) as fast as physically possible, then shuts down the drive motor to 0 RPM."
        }
    }

    public var acousticProfileLabel: String {
        switch self {
        case .standard:
            return "Continuous ~1x–4x spin during playback"
        case .hiFi:
            return "Quiet ~10x ingest → 0 dB (0 RPM) after ~3–5 min"
        case .ultraHiFi:
            return "High-RPM burst ingest → 0 dB (0 RPM) total silence"
        }
    }

    public var memoryFootprintLabel: String {
        switch self {
        case .standard:
            return "< 2 MB audio buffer"
        case .hiFi, .ultraHiFi:
            return "~650–750 MB Unified Memory (freed on eject)"
        }
    }
}

/// Persistent UserDefaults keys for optical engine settings.
public enum OpticalEngineDefaults {
    public static let keepCDInRAMDuringDigitalKey = "com.iDigiPlayer.keepCDInRAMDuringDigital"
    public static let engineModeKey = "com.iDigiPlayer.opticalEngineMode"
    public static let fetchOnlineMetadataKey = "com.iDigiPlayer.fetchOnlineMetadata"
}
