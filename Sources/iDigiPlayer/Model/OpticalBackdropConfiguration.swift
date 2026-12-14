import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Background theme presets available for the Optical CD Deck.
public enum OpticalDeckBackgroundPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case `default` = "default"
    case christmas = "christmas"
    case albumRainfall = "albumRainfall"
    case custom = "custom"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .default:
            return "Default Graphite"
        case .christmas:
            return "Christmas"
        case .albumRainfall:
            return "Album Rainfall"
        case .custom:
            return "Custom"
        }
    }

    public var shortLabel: String {
        switch self {
        case .default:
            return "Default"
        case .christmas:
            return "Christmas"
        case .albumRainfall:
            return "Album Rain"
        case .custom:
            return "Custom"
        }
    }

    public var subtitle: String {
        switch self {
        case .default:
            return "Classic anodized studio graphite with subtle active CD artwork glow."
        case .christmas:
            return "Warm festive crimson velvet with gentle low-CPU snowfall."
        case .albumRainfall:
            return "Slow-falling album covers and circular CD scans from your library."
        case .custom:
            return "Pick any color from the macOS Color Wheel or upload your own backdrop image."
        }
    }

    public var systemImage: String {
        switch self {
        case .default:
            return "circle.lefthalf.filled"
        case .christmas:
            return "snowflake"
        case .albumRainfall:
            return "square.stack.3d.down.right"
        case .custom:
            return "paintpalette"
        }
    }
}

/// Global seasonal / appearance theme preferences for the entire iDigi Player UI.
public enum AppThemeDefaults {
    public static let christmasThemeKey = "com.iDigiPlayer.christmasThemeEnabled"
    public static let autoAppliedChristmasYearKey = "com.iDigiPlayer.autoAppliedChristmasYear"
    public static let dismissedChristmasYearKey = "com.iDigiPlayer.dismissedChristmasYear"

    public static func isChristmasThemeEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: christmasThemeKey)
    }

    /// Updates global Christmas Theme and pairs the default Optical CD Deck backdrop
    /// with the festive red Christmas backdrop while preserving explicit Custom / Album Rain picks.
    public static func setChristmasThemeEnabled(
        _ enabled: Bool,
        defaults: UserDefaults = .standard,
        isUserOverride: Bool = true,
        date: Date = Date(),
        calendar: Calendar = .current
    ) {
        defaults.set(enabled, forKey: christmasThemeKey)
        if isUserOverride {
            let components = calendar.dateComponents([.year, .month], from: date)
            let year = components.year ?? 0
            let month = components.month ?? 0
            defaults.removeObject(forKey: autoAppliedChristmasYearKey)
            if !enabled && month == 12 {
                defaults.set(year, forKey: dismissedChristmasYearKey)
            } else if enabled {
                defaults.removeObject(forKey: dismissedChristmasYearKey)
            }
        }
        let currentPreset = OpticalBackdropDefaults.loadPreset(from: defaults)
        if enabled && currentPreset == .default {
            defaults.set(OpticalDeckBackgroundPreset.christmas.rawValue, forKey: OpticalBackdropDefaults.presetKey)
        } else if !enabled && currentPreset == .christmas {
            defaults.set(OpticalDeckBackgroundPreset.default.rawValue, forKey: OpticalBackdropDefaults.presetKey)
        }
    }

    /// Automatically enables Christmas Theme during December unless the user explicitly turned it off
    /// for the current December, and automatically turns it back off once December ends if it was auto-applied.
    public static func syncSeasonalThemeIfNeeded(
        date: Date = Date(),
        defaults: UserDefaults = .standard,
        calendar: Calendar = .current
    ) {
        let components = calendar.dateComponents([.year, .month], from: date)
        guard let year = components.year, let month = components.month else { return }

        if month == 12 {
            let dismissedYear = defaults.integer(forKey: dismissedChristmasYearKey)
            guard dismissedYear != year else { return }
            if !isChristmasThemeEnabled(in: defaults) {
                setChristmasThemeEnabled(true, defaults: defaults, isUserOverride: false, date: date, calendar: calendar)
                defaults.set(year, forKey: autoAppliedChristmasYearKey)
            }
        } else {
            let autoAppliedYear = defaults.integer(forKey: autoAppliedChristmasYearKey)
            if autoAppliedYear != 0 {
                setChristmasThemeEnabled(false, defaults: defaults, isUserOverride: false, date: date, calendar: calendar)
                defaults.removeObject(forKey: autoAppliedChristmasYearKey)
            }
        }
    }
}

private struct ChristmasThemeEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

public extension EnvironmentValues {
    var christmasThemeEnabled: Bool {
        get { self[ChristmasThemeEnabledKey.self] }
        set { self[ChristmasThemeEnabledKey.self] = newValue }
    }
}

/// Sub-mode when `.custom` background preset is active.
public enum OpticalCustomBackgroundMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case color = "color"
    case image = "image"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .color:
            return "Color Wheel"
        case .image:
            return "Custom Image"
        }
    }
}

/// Fit behavior for user-uploaded custom backdrop images.
public enum OpticalCustomImageFitMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case fill = "fill"
    case fit = "fit"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fill:
            return "Fill"
        case .fit:
            return "Fit"
        }
    }
}

/// Normalized sRGB color representation for custom optical deck backdrops.
public struct OpticalBackdropColor: Codable, Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public static let defaultCustom = OpticalBackdropColor(red: 0.14, green: 0.25, blue: 0.40)

    public init(red: Double, green: Double, blue: Double) {
        self.red = Self.clamp(red)
        self.green = Self.clamp(green)
        self.blue = Self.clamp(blue)
    }

    public init(nsColor: NSColor) {
        let srgb = nsColor.usingColorSpace(.sRGB) ?? nsColor
        self.init(
            red: Double(srgb.redComponent),
            green: Double(srgb.greenComponent),
            blue: Double(srgb.blueComponent)
        )
    }

    public var color: Color {
        Color(red: red, green: green, blue: blue)
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1.0)
    }

    public var hexString: String {
        let r = Int((red * 255.0).rounded())
        let g = Int((green * 255.0).rounded())
        let b = Int((blue * 255.0).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// Relative luminance (0...1) used to balance vignette contrast on bright custom colors.
    public var luminance: Double {
        0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    /// Four-stop diagonal metallic gradient harmonized from the user's selected color.
    public var harmonizedGradientColors: [Color] {
        let highlight = OpticalBackdropColor(
            red: red + (1.0 - red) * 0.16,
            green: green + (1.0 - green) * 0.16,
            blue: blue + (1.0 - blue) * 0.16
        )
        let midA = OpticalBackdropColor(
            red: red * 0.88,
            green: green * 0.88,
            blue: blue * 0.88
        )
        let midB = OpticalBackdropColor(
            red: red * 0.98,
            green: green * 0.98,
            blue: blue * 0.98
        )
        let shadow = OpticalBackdropColor(
            red: red * 0.66,
            green: green * 0.66,
            blue: blue * 0.66
        )
        return [highlight.color, midA.color, midB.color, shadow.color]
    }

    /// Quick-pick retro swatch options alongside the full color wheel.
    public static let curatedSwatches: [(name: String, color: OpticalBackdropColor)] = [
        ("Aqua Cobalt", OpticalBackdropColor(red: 0.14, green: 0.27, blue: 0.44)),
        ("Midnight Slate", OpticalBackdropColor(red: 0.14, green: 0.16, blue: 0.20)),
        ("Emerald", OpticalBackdropColor(red: 0.09, green: 0.30, blue: 0.22)),
        ("Burgundy", OpticalBackdropColor(red: 0.36, green: 0.10, blue: 0.14)),
        ("Royal Indigo", OpticalBackdropColor(red: 0.23, green: 0.16, blue: 0.38)),
        ("Warm Bronze", OpticalBackdropColor(red: 0.34, green: 0.22, blue: 0.12))
    ]

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(1.0, max(0.0, value))
    }
}

/// Persistent UserDefaults keys for Optical CD Deck background customization.
public enum OpticalBackdropDefaults {
    public static let presetKey = "com.iDigiPlayer.opticalDeckBackgroundPreset"
    public static let customModeKey = "com.iDigiPlayer.opticalDeckCustomMode"
    public static let customColorRedKey = "com.iDigiPlayer.opticalDeckCustomColorRed"
    public static let customColorGreenKey = "com.iDigiPlayer.opticalDeckCustomColorGreen"
    public static let customColorBlueKey = "com.iDigiPlayer.opticalDeckCustomColorBlue"
    public static let customImageFitKey = "com.iDigiPlayer.opticalDeckCustomImageFit"
    public static let customImageDimmingKey = "com.iDigiPlayer.opticalDeckCustomImageDimming"
    public static let customImageRevisionKey = "com.iDigiPlayer.opticalDeckCustomImageRevision"

    public static func loadPreset(from defaults: UserDefaults = .standard) -> OpticalDeckBackgroundPreset {
        guard let raw = defaults.string(forKey: presetKey),
              let preset = OpticalDeckBackgroundPreset(rawValue: raw) else {
            return .default
        }
        return preset
    }

    public static func loadCustomMode(from defaults: UserDefaults = .standard) -> OpticalCustomBackgroundMode {
        guard let raw = defaults.string(forKey: customModeKey),
              let mode = OpticalCustomBackgroundMode(rawValue: raw) else {
            return .color
        }
        return mode
    }

    public static func loadCustomColor(from defaults: UserDefaults = .standard) -> OpticalBackdropColor {
        guard defaults.object(forKey: customColorRedKey) != nil,
              defaults.object(forKey: customColorGreenKey) != nil,
              defaults.object(forKey: customColorBlueKey) != nil else {
            return .defaultCustom
        }
        return OpticalBackdropColor(
            red: defaults.double(forKey: customColorRedKey),
            green: defaults.double(forKey: customColorGreenKey),
            blue: defaults.double(forKey: customColorBlueKey)
        )
    }

    public static func saveCustomColor(_ color: OpticalBackdropColor, to defaults: UserDefaults = .standard) {
        defaults.set(color.red, forKey: customColorRedKey)
        defaults.set(color.green, forKey: customColorGreenKey)
        defaults.set(color.blue, forKey: customColorBlueKey)
    }

    public static func loadCustomImageFit(from defaults: UserDefaults = .standard) -> OpticalCustomImageFitMode {
        guard let raw = defaults.string(forKey: customImageFitKey),
              let fit = OpticalCustomImageFitMode(rawValue: raw) else {
            return .fill
        }
        return fit
    }

    public static func loadCustomImageDimming(from defaults: UserDefaults = .standard) -> Double {
        guard defaults.object(forKey: customImageDimmingKey) != nil else {
            return 0.25
        }
        let val = defaults.double(forKey: customImageDimmingKey)
        return val.isFinite ? min(0.85, max(0.0, val)) : 0.25
    }
}

/// Manages bounded, pre-oriented persistence of the user's custom Optical CD Deck backdrop image
/// so large user wallpapers never bloat GPU memory or block the main thread during window resize.
public final class CustomBackdropImageStore: @unchecked Sendable {
    public static let shared = CustomBackdropImageStore()
    public static let maxStoredPixelDimension = 2560

    public let directoryURL: URL
    private let fileManager = FileManager.default
    private let lock = NSLock()
    private var cachedRevision: Int = -1
    private var cachedMaxPixelSize: Int = 0
    private var cachedImage: NSImage?

    public init(directoryURL: URL? = nil) {
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directoryURL = appSupport
                .appendingPathComponent("iDigiPlayer", isDirectory: true)
                .appendingPathComponent("CustomBackdrops", isDirectory: true)
        }
    }

    public var storedImageURL: URL {
        directoryURL.appendingPathComponent("optical-deck-backdrop.png")
    }

    public var hasStoredImage: Bool {
        fileManager.fileExists(atPath: storedImageURL.path)
    }

    /// Downsamples and writes the selected image file to disk off the main thread, returning the
    /// loaded `NSImage` ready for immediate display.
    public func importImage(
        from sourceURL: URL,
        maxPixelSize: Int = CustomBackdropImageStore.maxStoredPixelDimension,
        defaults: UserDefaults = .standard
    ) -> NSImage? {
        guard let downsampled = Self.loadOrientedDownsampledCGImage(from: sourceURL, maxPixelSize: maxPixelSize) else {
            return nil
        }

        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let tempURL = directoryURL.appendingPathComponent("optical-deck-backdrop.tmp.png")
            guard let destination = CGImageDestinationCreateWithURL(
                tempURL as CFURL,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else {
                return nil
            }
            CGImageDestinationAddImage(destination, downsampled, nil)
            guard CGImageDestinationFinalize(destination) else {
                try? fileManager.removeItem(at: tempURL)
                return nil
            }
            if fileManager.fileExists(atPath: storedImageURL.path) {
                try fileManager.removeItem(at: storedImageURL)
            }
            try fileManager.moveItem(at: tempURL, to: storedImageURL)

            let image = NSImage(
                cgImage: downsampled,
                size: NSSize(width: downsampled.width, height: downsampled.height)
            )
            let nextRevision = defaults.integer(forKey: OpticalBackdropDefaults.customImageRevisionKey) &+ 1
            lock.lock()
            cachedImage = image
            cachedRevision = nextRevision
            cachedMaxPixelSize = maxPixelSize
            lock.unlock()
            defaults.set(nextRevision, forKey: OpticalBackdropDefaults.customImageRevisionKey)
            return image
        } catch {
            return nil
        }
    }

    /// Loads the stored custom backdrop image, caching by revision so SwiftUI renders never re-read disk.
    public func loadImage(revision: Int, maxPixelSize: Int = CustomBackdropImageStore.maxStoredPixelDimension) -> NSImage? {
        lock.lock()
        if cachedRevision == revision, cachedMaxPixelSize >= maxPixelSize, let cachedImage {
            lock.unlock()
            return cachedImage
        }
        lock.unlock()

        guard fileManager.fileExists(atPath: storedImageURL.path),
              let cg = Self.loadOrientedDownsampledCGImage(from: storedImageURL, maxPixelSize: maxPixelSize) else {
            lock.lock()
            cachedRevision = revision
            cachedMaxPixelSize = maxPixelSize
            cachedImage = nil
            lock.unlock()
            return nil
        }

        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        lock.lock()
        if cachedRevision != revision || maxPixelSize > cachedMaxPixelSize || cachedImage == nil {
            cachedRevision = revision
            cachedMaxPixelSize = maxPixelSize
            cachedImage = image
        }
        lock.unlock()
        return image
    }

    public func clearImage(defaults: UserDefaults = .standard) {
        try? fileManager.removeItem(at: storedImageURL)
        let nextRevision = defaults.integer(forKey: OpticalBackdropDefaults.customImageRevisionKey) &+ 1
        lock.lock()
        cachedImage = nil
        cachedRevision = nextRevision
        cachedMaxPixelSize = 0
        lock.unlock()
        defaults.set(nextRevision, forKey: OpticalBackdropDefaults.customImageRevisionKey)
    }

    /// Decodes an image source with EXIF orientation applied and bounded to `maxPixelSize`.
    public static func loadOrientedDownsampledCGImage(from url: URL, maxPixelSize: Int) -> CGImage? {
        let clampedMax = max(64, maxPixelSize)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: clampedMax,
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
            return thumb
        }
        guard let original = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let longest = max(original.width, original.height)
        let scale = longest > clampedMax ? Double(clampedMax) / Double(longest) : 1.0
        let width = max(1, Int((Double(original.width) * scale).rounded()))
        let height = max(1, Int((Double(original.height) * scale).rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(original, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}
