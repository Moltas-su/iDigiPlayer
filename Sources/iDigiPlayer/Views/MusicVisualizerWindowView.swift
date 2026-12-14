import SwiftUI
import AppKit
import QuartzCore

/// Represents an sRGB color safe to pass across concurrency boundaries.
public struct VisualizerColorRGB: Sendable, Equatable {
    public let red: CGFloat
    public let green: CGFloat
    public let blue: CGFloat

    public init(red: CGFloat, green: CGFloat, blue: CGFloat) {
        self.red = min(1, max(0, red))
        self.green = min(1, max(0, green))
        self.blue = min(1, max(0, blue))
    }

    public var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: 1.0)
    }

    public static let pureWhite = VisualizerColorRGB(red: 1.0, green: 1.0, blue: 1.0)
    public static let softWhite = VisualizerColorRGB(red: 0.90, green: 0.92, blue: 0.96)
}

/// Processes album artwork off the main thread for the visualizer's high-contrast waveform color palette.
public enum VisualizerArtworkProcessor {
    public static let defaultPalette: [VisualizerColorRGB] = [
        .pureWhite,
        .softWhite
    ]

    /// Masks a CD disc scan into a crisp circular disc with a transparent outer background
    /// and a punched-out transparent center spindle hole, trimming flatbed scanner corners.
    public static func maskDiscToCircle(_ source: CGImage, targetSize: Int = 180) -> CGImage? {
        let dim = max(32, targetSize)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let size = CGFloat(dim)
        let inset = max(1.5, size * 0.018)
        let outerRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
        let holeDiameter = size * 0.13
        let holeRect = CGRect(
            x: (size - holeDiameter) * 0.5,
            y: (size - holeDiameter) * 0.5,
            width: holeDiameter,
            height: holeDiameter
        )

        ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))

        let donutPath = CGMutablePath()
        donutPath.addEllipse(in: outerRect)
        donutPath.addEllipse(in: holeRect)

        ctx.saveGState()
        ctx.addPath(donutPath)
        ctx.clip(using: .evenOdd)
        ctx.interpolationQuality = .high

        let srcW = CGFloat(max(1, source.width))
        let srcH = CGFloat(max(1, source.height))
        let fillScale = max(size / srcW, size / srcH)
        let drawW = srcW * fillScale
        let drawH = srcH * fillScale
        let drawRect = CGRect(x: (size - drawW) * 0.5, y: (size - drawH) * 0.5, width: drawW, height: drawH)
        ctx.draw(source, in: drawRect)
        ctx.restoreGState()

        // Subtle polycarbonate outer and inner spindle-hole rims so dark CDs read cleanly on black.
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.24))
        ctx.setLineWidth(1.0)
        ctx.strokeEllipse(in: outerRect.insetBy(dx: 0.5, dy: 0.5))
        ctx.strokeEllipse(in: holeRect)

        return ctx.makeImage()
    }

    /// Extracts 2–3 distinct, bright, album-matched colors for the oscilloscope trace.
    /// Guarantees contrast over the pitch-black background and falls back to crisp white for monochrome covers.
    public static func extractVisualizerColors(from source: CGImage) -> [VisualizerColorRGB] {
        let sampleSize = 24
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)

        let drew = pixels.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress,
                  let ctx = CGContext(
                    data: baseAddress,
                    width: sampleSize,
                    height: sampleSize,
                    bitsPerComponent: 8,
                    bytesPerRow: sampleSize * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .medium
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))
            ctx.draw(source, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))
            return true
        }

        guard drew else { return defaultPalette }

        struct HueBucket {
            var weightSum: Double = 0
            var rSum: Double = 0
            var gSum: Double = 0
            var bSum: Double = 0
        }

        let bucketCount = 18
        var buckets = Array(repeating: HueBucket(), count: bucketCount)

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255.0
            let g = Double(pixels[i + 1]) / 255.0
            let b = Double(pixels[i + 2]) / 255.0

            let (hue, sat, bri) = rgbToHSB(r: r, g: g, b: b)
            guard bri >= 0.14, sat >= 0.18 else { continue }

            let bucketIndex = min(bucketCount - 1, max(0, Int((hue * Double(bucketCount)).rounded(.down))))
            let weight = sat * sat * (0.35 + 0.65 * bri)
            buckets[bucketIndex].weightSum += weight
            buckets[bucketIndex].rSum += r * weight
            buckets[bucketIndex].gSum += g * weight
            buckets[bucketIndex].bSum += b * weight
        }

        let rankedBuckets = buckets.enumerated()
            .filter { $0.element.weightSum > 0.01 }
            .sorted { $0.element.weightSum > $1.element.weightSum }

        var chosen: [(hue: Double, color: VisualizerColorRGB)] = []
        for entry in rankedBuckets {
            let b = entry.element
            let avgR = b.rSum / b.weightSum
            let avgG = b.gSum / b.weightSum
            let avgB = b.bSum / b.weightSum
            let (hue, sat, bri) = rgbToHSB(r: avgR, g: avgG, b: avgB)

            let tooClose = chosen.contains { existing in
                let rawDelta = abs(existing.hue - hue)
                let circularDelta = min(rawDelta, 1.0 - rawDelta)
                return circularDelta < 0.11
            }
            if tooClose { continue }

            // Lift brightness so dark-toned album colors remain vivid and readable over the fogged backdrop.
            let liftedSat = min(0.94, max(0.50, sat * 1.12))
            let liftedBri = max(0.92, bri)
            let (outR, outG, outB) = hsbToRGB(hue: hue, saturation: liftedSat, brightness: liftedBri)
            chosen.append((hue: hue, color: VisualizerColorRGB(red: outR, green: outG, blue: outB)))
            if chosen.count == 3 { break }
        }

        switch chosen.count {
        case 0:
            return defaultPalette
        case 1:
            let primary = chosen[0].color
            let highlight = VisualizerColorRGB(
                red: primary.red * 0.55 + 0.45,
                green: primary.green * 0.55 + 0.45,
                blue: primary.blue * 0.55 + 0.45
            )
            return [primary, highlight, primary]
        default:
            return chosen.map(\.color)
        }
    }

    private static func rgbToHSB(r: Double, g: Double, b: Double) -> (hue: Double, sat: Double, bri: Double) {
        let maxV = max(r, max(g, b))
        let minV = min(r, min(g, b))
        let delta = maxV - minV
        let bri = maxV
        let sat = maxV > 0 ? delta / maxV : 0
        guard delta > 1e-6 else { return (0, 0, bri) }

        var hue: Double
        if maxV == r {
            hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
        } else if maxV == g {
            hue = (b - r) / delta + 2
        } else {
            hue = (r - g) / delta + 4
        }
        hue /= 6
        if hue < 0 { hue += 1 }
        return (hue, sat, bri)
    }

    private static func hsbToRGB(hue: Double, saturation: Double, brightness: Double) -> (Double, Double, Double) {
        guard saturation > 0 else { return (brightness, brightness, brightness) }
        let h = (hue * 6).truncatingRemainder(dividingBy: 6)
        let sector = Int(floor(h))
        let f = h - Double(sector)
        let p = brightness * (1 - saturation)
        let q = brightness * (1 - saturation * f)
        let t = brightness * (1 - saturation * (1 - f))

        switch sector {
        case 0: return (brightness, t, p)
        case 1: return (q, brightness, p)
        case 2: return (p, brightness, t)
        case 3: return (p, q, brightness)
        case 4: return (t, p, brightness)
        default: return (brightness, p, q)
        }
    }
}

/// Coordinates the lifecycle and native Space fullscreen presentation of the separate Visualizer NSWindow.
@MainActor
public final class VisualizerWindowController: NSObject, ObservableObject, NSWindowDelegate {
    @Published public private(set) var isOpen: Bool = false

    private var window: NSWindow?

    public override init() {
        super.init()
    }

    public func toggle(
        detector: AudioCDDetector,
        playback: AudioPlaybackController,
        localLibrary: LocalMusicLibraryManager,
        digitalEngine: DigitalAudioPlayerEngine,
        navidromeManager: NavidromeServerManager
    ) {
        if isOpen {
            close()
        } else {
            open(
                detector: detector,
                playback: playback,
                localLibrary: localLibrary,
                digitalEngine: digitalEngine,
                navidromeManager: navidromeManager
            )
        }
    }

    public func open(
        detector: AudioCDDetector,
        playback: AudioPlaybackController,
        localLibrary: LocalMusicLibraryManager,
        digitalEngine: DigitalAudioPlayerEngine,
        navidromeManager: NavidromeServerManager
    ) {
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            isOpen = true
            if !existing.styleMask.contains(.fullScreen) {
                existing.toggleFullScreen(nil)
            }
            return
        }

        let initialRect = (NSScreen.main?.visibleFrame).map {
            NSRect(x: $0.midX - 640, y: $0.midY - 400, width: 1280, height: 800)
        } ?? NSRect(x: 100, y: 100, width: 1280, height: 800)

        let win = NSWindow(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Visualizer"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.backgroundColor = .black
        win.appearance = NSAppearance(named: .darkAqua)
        win.isOpaque = true
        win.isReleasedWhenClosed = false
        win.isMovableByWindowBackground = true
        win.contentMinSize = CGSize(width: 640, height: 420)
        win.collectionBehavior = [.fullScreenPrimary, .managed]
        win.delegate = self

        let rootView = MusicVisualizerWindowView(
            detector: detector,
            playback: playback,
            localLibrary: localLibrary,
            digitalEngine: digitalEngine,
            navidromeManager: navidromeManager,
            visualizerController: self
        )
        win.contentViewController = NSHostingController(rootView: rootView)

        self.window = win
        self.isOpen = true

        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self, weak win] in
            guard let self, let win, self.window === win, win.isVisible,
                  !win.styleMask.contains(.fullScreen) else { return }
            win.toggleFullScreen(nil)
        }
    }

    public func close() {
        isOpen = false
        guard let existing = window else { return }
        existing.close()
    }

    nonisolated public func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            self.window?.contentViewController = nil
            self.window = nil
            self.isOpen = false
        }
    }
}

/// Separate macOS window hosting the fullscreen album-art/CD rainfall and album-matched oscilloscope visualizer.
public struct MusicVisualizerWindowView: View {

    @ObservedObject var detector: AudioCDDetector
    @ObservedObject var playback: AudioPlaybackController
    @ObservedObject var localLibrary: LocalMusicLibraryManager
    @ObservedObject var digitalEngine: DigitalAudioPlayerEngine
    @ObservedObject var navidromeManager: NavidromeServerManager
    @ObservedObject var visualizerController: VisualizerWindowController

    @AppStorage("com.iDigiPlayer.appPlayerMode") private var playerMode: AppPlayerMode = .opticalCD
    @AppStorage("iDigiPlayer.visualizer.latencyMilliseconds") private var scopeLatency = 0.0
    @AppStorage("iDigiPlayer.rightWing.scopeWindowSeconds") private var scopeWindowSeconds = 0.04
    @AppStorage("iDigiPlayer.rightWing.scopeGainDB") private var scopeGainDB = 0.0

    @StateObject private var artworkPool = VisualizerLibraryArtworkPool()
    @StateObject private var keyboardMonitor = KeyboardControlMonitor()

    @State private var waveformPalette: [VisualizerColorRGB] = VisualizerArtworkProcessor.defaultPalette
    @State private var artworkStyleToken: String = "initial"

    private var visualizerWindow: Double {
        scopeWindowSeconds.isFinite ? max(0.005, min(0.250, scopeWindowSeconds)) : 0.04
    }

    private var activeIsPlaying: Bool {
        playerMode == .opticalCD
            ? playback.playbackState == .playing
            : digitalEngine.playbackState == .playing
    }

    private var activeArtworkToken: String {
        switch playerMode {
        case .opticalCD:
            let frontID = detector.albumFrontCover.map { ObjectIdentifier($0).hashValue } ?? 0
            let discID = detector.discArtwork.map { ObjectIdentifier($0).hashValue } ?? 0
            return "cd|\(detector.discID ?? detector.discTitle)|\(frontID)|\(discID)"
        case .digitalLibrary:
            guard let track = digitalEngine.currentTrack else {
                return "digital|none"
            }
            let sourceTag: String = switch track.source {
            case .local: "local"
            case .navidrome: "navidrome"
            }
            let navLoaded = navidromeManager.albumFrontCovers[track.albumID] != nil ? 1 : 0
            let localLoaded = localLibrary.customFrontCovers[track.albumID] != nil ? 1 : 0
            let rev = navidromeManager.coverRevisionByAlbumID[track.albumID] ?? 0
            return "digital|\(sourceTag)|\(track.albumID)|\(track.coverArtID ?? "")|\(track.localArtworkURL?.path ?? "")|\(navLoaded)|\(localLoaded)|\(rev)"
        }
    }

    private var poolRefreshToken: String {
        "\(localLibrary.albums.count)|\(navidromeManager.albums.count)|\(detector.discID ?? "")|\(detector.albumFrontCover != nil)"
    }

    public var body: some View {
        MusicVisualizerCanvasView(
            isPlaying: activeIsPlaying,
            samples: {
                playerMode == .opticalCD
                    ? playback.currentOscilloscopeSlice(
                        windowSeconds: visualizerWindow,
                        pointCount: 512,
                        latencyMilliseconds: scopeLatency
                    )
                    : digitalEngine.visualizerSnapshot(
                        windowSeconds: visualizerWindow,
                        latencyMilliseconds: scopeLatency
                    )
            },
            capture: { [mode = playerMode] enabled in
                digitalEngine.setVisualizerEnabled(enabled && mode == .digitalLibrary)
            },
            dismiss: {
                visualizerController.close()
            },
            gain: scopeGainDB.isFinite ? pow(10, max(-6, min(12, scopeGainDB)) / 20) : 1,
            waveformPalette: waveformPalette,
            artworkStyleToken: artworkStyleToken,
            rainfallCovers: artworkPool.covers,
            rainfallDiscs: artworkPool.discs,
            rainfallVersion: artworkPool.version
        )
        .id(playerMode)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .ignoresSafeArea()
        .background {
            WindowAccessor { window in
                guard let window else { return }
                keyboardMonitor.start(
                    window: window,
                    hasDirectEntry: { true },
                    onCommand: handleKeyboardCommand
                )
            }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        }
        .onChange(of: playerMode) { _, newMode in
            if newMode != .digitalLibrary {
                digitalEngine.setVisualizerEnabled(false)
            }
        }
        .task(id: poolRefreshToken) {
            artworkPool.startLoading(
                localLibrary: localLibrary,
                navidromeManager: navidromeManager,
                detector: detector
            )
        }
        .task(id: activeArtworkToken) {
            await resolvePlayingArtworkAndStyle(token: activeArtworkToken)
        }
        .onDisappear {
            digitalEngine.setVisualizerEnabled(false)
            keyboardMonitor.stop()
        }
    }

    private func handleKeyboardCommand(_ command: KeyboardCommand) {
        if command == .cancelDirectTrack {
            visualizerController.close()
            return
        }

        if playerMode == .digitalLibrary {
            switch command {
            case .togglePlayPause:
                digitalEngine.togglePlayPause()
            case .stop:
                digitalEngine.stop()
            case .nextTrack:
                digitalEngine.nextTrack()
            case .previousTrack:
                digitalEngine.previousTrack()
            case .scrub(let seconds):
                digitalEngine.scrub(by: seconds)
            case .adjustVolume(let delta):
                digitalEngine.adjustVolume(by: delta)
            case .toggleMute:
                digitalEngine.toggleMute()
            case .directTrackDigit, .commitDirectTrack, .deleteDirectTrackDigit, .cancelDirectTrack:
                break
            }
            return
        }

        switch command {
        case .togglePlayPause:
            playback.togglePlayPause()
        case .stop:
            playback.stop()
        case .nextTrack:
            playback.nextTrack()
        case .previousTrack:
            playback.previousTrack()
        case .scrub(let seconds):
            playback.scrub(by: seconds)
        case .adjustVolume(let delta):
            playback.adjustVolume(by: delta)
        case .toggleMute:
            playback.toggleMute()
        case .directTrackDigit, .commitDirectTrack, .deleteDirectTrackDigit, .cancelDirectTrack:
            break
        }
    }

    private func resolvePlayingArtworkAndStyle(token: String) async {
        let sourceCG: CGImage? = await resolvePlayingCoverCGImage()
        guard !Task.isCancelled else { return }

        guard let sourceCG else {
            waveformPalette = VisualizerArtworkProcessor.defaultPalette
            artworkStyleToken = token
            return
        }

        let palette = await Task.detached(priority: .userInitiated) {
            VisualizerArtworkProcessor.extractVisualizerColors(from: sourceCG)
        }.value

        guard !Task.isCancelled else { return }
        waveformPalette = palette
        artworkStyleToken = token
    }

    private func resolvePlayingCoverCGImage() async -> CGImage? {
        switch playerMode {
        case .opticalCD:
            let image = detector.albumFrontCover ?? detector.discArtwork
            return image?.cgImage(forProposedRect: nil, context: nil, hints: nil)

        case .digitalLibrary:
            guard let track = digitalEngine.currentTrack else { return nil }
            switch track.source {
            case .navidrome:
                if let mem = navidromeManager.albumFrontCovers[track.albumID],
                   let cg = mem.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    return cg
                }
                if let fetched = await navidromeManager.thumbnailImage(
                    albumID: track.albumID,
                    coverArtID: track.coverArtID
                ) {
                    return fetched.cgImage(forProposedRect: nil, context: nil, hints: nil)
                }
                return nil

            case .local:
                if let custom = localLibrary.customFrontCovers[track.albumID],
                   let cg = custom.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    return cg
                }
                let album = localLibrary.album(withID: track.albumID)
                let artURL = track.localArtworkURL ?? album?.localArtworkURL
                return await Task.detached(priority: .userInitiated) { () -> CGImage? in
                    if let album,
                       let archived = MetadataArchiveStore.shared.loadDigitalAlbumFrontCover(for: album, maxPixelSize: 480) {
                        return archived
                    }
                    guard !Task.isCancelled, let artURL else { return nil }
                    return MetadataArchiveStore.loadThumbnail(from: artURL, maxPixelSize: 480)
                }.value
            }
        }
    }
}

/// Layer-backed AppKit view rendering falling album cover rainfall over a pitch-black background
/// and a 60–120 Hz display-synchronized oscilloscope trace colored to match the playing album.
private struct MusicVisualizerCanvasView: NSViewRepresentable {
    let isPlaying: Bool
    let samples: () -> [Float]
    let capture: (Bool) -> Void
    let dismiss: () -> Void
    let gain: Double
    let waveformPalette: [VisualizerColorRGB]
    let artworkStyleToken: String
    let rainfallCovers: [CGImage]
    let rainfallDiscs: [CGImage]
    let rainfallVersion: Int

    func makeNSView(context: Context) -> ScopeView { ScopeView() }

    func updateNSView(_ view: ScopeView, context: Context) {
        view.samples = samples
        view.capture = capture
        view.dismiss = dismiss
        view.isPlaying = isPlaying
        view.gain = gain
        view.updateArtworkStyle(
            palette: waveformPalette,
            token: artworkStyleToken
        )
        view.updateRainfallAssets(covers: rainfallCovers, discs: rainfallDiscs, version: rainfallVersion)
        view.refreshActivity()
    }

    static func dismantleNSView(_ view: ScopeView, coordinator: ()) {
        view.stop()
    }

    final class ScopeView: NSView {
        var samples: () -> [Float] = { [] }
        var capture: (Bool) -> Void = { _ in }
        var dismiss: () -> Void = {}
        var isPlaying = false
        var gain: Double = 1

        private var captureRunning = false
        private var frameLink: CADisplayLink?
        private var lastFrameTimestamp: CFTimeInterval?

        private let rainfallContainerLayer = CALayer()
        private let rainfallMaskLayer = CAGradientLayer()

        private let waveformGlowGradientLayer = CAGradientLayer()
        private let waveformGlowMaskLayer = CAShapeLayer()
        private let waveformCoreGradientLayer = CAGradientLayer()
        private let waveformCoreMaskLayer = CAShapeLayer()

        private var appliedStyleToken: String = ""
        private var appliedRainfallVersion: Int = -1
        private var rainfallCovers: [CGImage] = []
        private var rainfallDiscs: [CGImage] = []
        private var assignedTileCoverPoolCount: Int = 0
        private var assignedTileDiscPoolCount: Int = 0
        private var nextCoverCursor: Int = 0
        private var nextDiscCursor: Int = 0
        private var assetMixCursor: Int = 0
        private var lastLayoutSize: CGSize = .zero

        private struct RainfallTile {
            let layer: CALayer
            let columnIndex: Int
            let plane: Int
            var y: CGFloat
            let size: CGFloat
            let speed: CGFloat
            var gapAbove: CGFloat
            let cornerRadius: CGFloat
            let borderWidth: CGFloat
        }

        private var tiles: [RainfallTile] = []

        @MainActor private final class FrameTarget: NSObject {
            weak var view: ScopeView?
            @objc func tick(_ link: CADisplayLink) { view?.renderFrame() }
        }
        private let frameTarget = FrameTarget()
        private var observers: [NSObjectProtocol] = []
        private var trace: [Float] = []

        override var isOpaque: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor

            setupLayers()
            frameTarget.view = self
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        private func setupLayers() {
            guard let root = layer else { return }

            rainfallMaskLayer.type = .axial
            rainfallMaskLayer.startPoint = CGPoint(x: 0.5, y: 1.0)
            rainfallMaskLayer.endPoint = CGPoint(x: 0.5, y: 0.0)
            rainfallMaskLayer.colors = [
                NSColor.clear.cgColor,
                NSColor.white.cgColor,
                NSColor.white.cgColor,
                NSColor.clear.cgColor
            ]
            rainfallMaskLayer.locations = [0.0, 0.04, 0.96, 1.0]
            rainfallMaskLayer.actions = ["bounds": NSNull(), "position": NSNull()]

            rainfallContainerLayer.masksToBounds = true
            rainfallContainerLayer.mask = rainfallMaskLayer
            rainfallContainerLayer.actions = ["bounds": NSNull(), "position": NSNull()]
            root.addSublayer(rainfallContainerLayer)

            let defaultCGColors = VisualizerArtworkProcessor.defaultPalette.map(\.cgColor)

            waveformGlowMaskLayer.fillColor = nil
            waveformGlowMaskLayer.strokeColor = NSColor.white.cgColor
            waveformGlowMaskLayer.lineWidth = 9.0
            waveformGlowMaskLayer.lineJoin = .round
            waveformGlowMaskLayer.lineCap = .round
            waveformGlowMaskLayer.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull()]

            waveformGlowGradientLayer.type = .axial
            waveformGlowGradientLayer.startPoint = CGPoint(x: 0.06, y: 0.5)
            waveformGlowGradientLayer.endPoint = CGPoint(x: 0.94, y: 0.5)
            waveformGlowGradientLayer.colors = defaultCGColors
            waveformGlowGradientLayer.opacity = 0.24
            waveformGlowGradientLayer.mask = waveformGlowMaskLayer
            waveformGlowGradientLayer.actions = ["bounds": NSNull(), "position": NSNull()]
            root.addSublayer(waveformGlowGradientLayer)

            waveformCoreMaskLayer.fillColor = nil
            waveformCoreMaskLayer.strokeColor = NSColor.white.cgColor
            waveformCoreMaskLayer.lineWidth = 3.0
            waveformCoreMaskLayer.lineJoin = .round
            waveformCoreMaskLayer.lineCap = .round
            waveformCoreMaskLayer.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull()]

            waveformCoreGradientLayer.type = .axial
            waveformCoreGradientLayer.startPoint = CGPoint(x: 0.06, y: 0.5)
            waveformCoreGradientLayer.endPoint = CGPoint(x: 0.94, y: 0.5)
            waveformCoreGradientLayer.colors = defaultCGColors
            waveformCoreGradientLayer.opacity = 1.0
            waveformCoreGradientLayer.mask = waveformCoreMaskLayer
            waveformCoreGradientLayer.actions = ["bounds": NSNull(), "position": NSNull()]
            root.addSublayer(waveformCoreGradientLayer)
        }

        func updateArtworkStyle(
            palette: [VisualizerColorRGB],
            token: String
        ) {
            guard token != appliedStyleToken else { return }
            appliedStyleToken = token

            let colors: [CGColor]
            if palette.count >= 2 {
                colors = palette.map(\.cgColor)
            } else if let single = palette.first {
                colors = [single.cgColor, single.cgColor]
            } else {
                colors = VisualizerArtworkProcessor.defaultPalette.map(\.cgColor)
            }

            let colorFade = CATransition()
            colorFade.type = .fade
            colorFade.duration = 0.65
            colorFade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            waveformCoreGradientLayer.add(colorFade, forKey: "paletteFade")
            waveformGlowGradientLayer.add(colorFade, forKey: "paletteFade")

            waveformCoreGradientLayer.colors = colors
            waveformGlowGradientLayer.colors = colors
        }

        func updateRainfallAssets(covers: [CGImage], discs: [CGImage], version: Int) {
            guard version != appliedRainfallVersion else { return }
            appliedRainfallVersion = version
            rainfallCovers = covers
            rainfallDiscs = discs
            assignMissingOrRefreshTileCovers()
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rainfallContainerLayer.frame = bounds
            rainfallMaskLayer.frame = bounds
            waveformGlowGradientLayer.frame = bounds
            waveformGlowMaskLayer.frame = bounds
            waveformCoreGradientLayer.frame = bounds
            waveformCoreMaskLayer.frame = bounds

            if abs(lastLayoutSize.width - bounds.width) > 4 || abs(lastLayoutSize.height - bounds.height) > 4 {
                lastLayoutSize = bounds.size
                rebuildRainfallGrid()
            }
            CATransaction.commit()
            updatePath()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            let scale = window?.backingScaleFactor ?? 2
            waveformGlowMaskLayer.contentsScale = scale
            waveformCoreMaskLayer.contentsScale = scale
            for tile in tiles {
                tile.layer.contentsScale = scale
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            if let window {
                for name in [NSWindow.didChangeOcclusionStateNotification,
                             NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
                    observers.append(NotificationCenter.default.addObserver(
                        forName: name, object: window, queue: .main
                    ) { [weak self] _ in
                        MainActor.assumeIsolated { self?.refreshActivity() }
                    })
                }
                window.makeFirstResponder(self)
            }
            refreshActivity()
        }

        func refreshActivity() {
            let running = isPlaying && window?.occlusionState.contains(.visible) == true
            if captureRunning != running {
                captureRunning = running
                capture(running)
            }
            if running && frameLink == nil {
                lastFrameTimestamp = nil
                let link = displayLink(target: frameTarget, selector: #selector(FrameTarget.tick(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                link.add(to: .main, forMode: .common)
                frameLink = link
            } else if !running && frameLink != nil {
                frameLink?.invalidate()
                frameLink = nil
                lastFrameTimestamp = nil
                trace = []
                updatePath()
            }
        }

        private func renderFrame() {
            let now = CACurrentMediaTime()
            let dt: CGFloat
            if let last = lastFrameTimestamp {
                dt = CGFloat(min(0.05, max(0, now - last)))
            } else {
                dt = 0
            }
            lastFrameTimestamp = now

            trace = samples()

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            advanceRainfall(dt: dt)
            applyWaveformPath()
            CATransaction.commit()
        }

        func stop() {
            frameLink?.invalidate()
            frameLink = nil
            lastFrameTimestamp = nil
            if captureRunning {
                captureRunning = false
                capture(false)
            }
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
        }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 {
                dismiss()
            } else {
                super.keyDown(with: event)
            }
        }

        // MARK: - Album Cover Rainfall

        private func rebuildRainfallGrid() {
            tiles.forEach { $0.layer.removeFromSuperlayer() }
            tiles.removeAll(keepingCapacity: true)

            guard bounds.width > 80, bounds.height > 80 else { return }

            let scale = window?.backingScaleFactor ?? 2
            let borderColor = NSColor.white.withAlphaComponent(0.09).cgColor

            // Two depth planes: distant small/slow tiles behind larger mid-ground tiles.
            struct PlaneSpec {
                let plane: Int
                let spacing: CGFloat
                let tileSize: CGFloat
                let baseSpeed: CGFloat
                let opacity: Float
                let cornerRadius: CGFloat
            }

            let specs = [
                PlaneSpec(plane: 0, spacing: 156, tileSize: 96, baseSpeed: 9, opacity: 0.16, cornerRadius: 6),
                PlaneSpec(plane: 1, spacing: 212, tileSize: 142, baseSpeed: 15, opacity: 0.27, cornerRadius: 8)
            ]

            for spec in specs {
                let colCount = max(4, Int((bounds.width / spec.spacing).rounded()) + 1)
                let edgeInset = spec.tileSize * 0.42
                let usableWidth = max(1, bounds.width - 2 * edgeInset)
                let stepX = usableWidth / CGFloat(max(1, colCount - 1))

                for col in 0..<colCount {
                    let isEdgeCol = (col == 0 || col == colCount - 1)
                    let jitterX: CGFloat = isEdgeCol ? 0 : CGFloat(((col * 37 + spec.plane * 19) % 17) - 8)
                    let centerX = edgeInset + CGFloat(col) * stepX + jitterX
                    let colSpeed = spec.baseSpeed + CGFloat((col * 13 + spec.plane * 7) % 5)

                    // Start at/above the top edge so every column (including top-left) is filled immediately.
                    let startOffset = CGFloat((col * 47 + spec.plane * 67) % Int(spec.tileSize * 0.85))
                    var cursorY = bounds.height + spec.tileSize * 0.35 - startOffset

                    while cursorY > -spec.tileSize * 1.4 {
                        let gap = CGFloat(52 + ((col * 29 + tiles.count * 17) % 68))
                        let tileLayer = CALayer()
                        tileLayer.bounds = CGRect(x: 0, y: 0, width: spec.tileSize, height: spec.tileSize)
                        tileLayer.position = CGPoint(x: centerX, y: cursorY)
                        tileLayer.masksToBounds = true
                        tileLayer.opacity = spec.opacity
                        tileLayer.contentsScale = scale
                        tileLayer.borderColor = borderColor
                        tileLayer.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull()]

                        let planeBorderWidth: CGFloat = spec.plane == 1 ? 1 : 0
                        applyAsset(
                            nextRainfallAsset(),
                            to: tileLayer,
                            cornerRadius: spec.cornerRadius,
                            borderWidth: planeBorderWidth
                        )

                        rainfallContainerLayer.addSublayer(tileLayer)
                        tiles.append(RainfallTile(
                            layer: tileLayer,
                            columnIndex: col,
                            plane: spec.plane,
                            y: cursorY,
                            size: spec.tileSize,
                            speed: colSpeed,
                            gapAbove: gap,
                            cornerRadius: spec.cornerRadius,
                            borderWidth: planeBorderWidth
                        ))

                        cursorY -= (spec.tileSize + gap)
                    }
                }
            }
        }

        private func assignMissingOrRefreshTileCovers() {
            guard !tiles.isEmpty, (!rainfallCovers.isEmpty || !rainfallDiscs.isEmpty) else { return }
            let coversGrewSignificantly = assignedTileCoverPoolCount < 8 && rainfallCovers.count > assignedTileCoverPoolCount
            let discsNewlyAvailable = assignedTileDiscPoolCount == 0 && !rainfallDiscs.isEmpty
            let shouldRedistribute = coversGrewSignificantly || discsNewlyAvailable
            assignedTileCoverPoolCount = rainfallCovers.count
            assignedTileDiscPoolCount = rainfallDiscs.count

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for tile in tiles {
                if tile.layer.contents == nil || shouldRedistribute {
                    applyAsset(
                        nextRainfallAsset(),
                        to: tile.layer,
                        cornerRadius: tile.cornerRadius,
                        borderWidth: tile.borderWidth
                    )
                }
            }
            CATransaction.commit()
        }

        private func nextRainfallAsset() -> (image: CGImage, isDisc: Bool)? {
            let hasCovers = !rainfallCovers.isEmpty
            let hasDiscs = !rainfallDiscs.isEmpty
            guard hasCovers || hasDiscs else { return nil }

            let pickDisc: Bool
            if hasCovers && hasDiscs {
                // Mix ~45% circular CD discs with ~55% square album covers.
                pickDisc = (assetMixCursor % 9).isMultiple(of: 2)
                assetMixCursor &+= 1
            } else {
                pickDisc = hasDiscs
            }

            if pickDisc {
                let img = rainfallDiscs[nextDiscCursor % rainfallDiscs.count]
                nextDiscCursor = (nextDiscCursor + 1) % rainfallDiscs.count
                return (img, true)
            } else {
                let img = rainfallCovers[nextCoverCursor % rainfallCovers.count]
                nextCoverCursor = (nextCoverCursor + 1) % rainfallCovers.count
                return (img, false)
            }
        }

        private func applyAsset(
            _ asset: (image: CGImage, isDisc: Bool)?,
            to tileLayer: CALayer,
            cornerRadius: CGFloat,
            borderWidth: CGFloat
        ) {
            guard let asset else {
                tileLayer.contents = nil
                tileLayer.isHidden = true
                return
            }
            tileLayer.contents = asset.image
            tileLayer.isHidden = false
            if asset.isDisc {
                tileLayer.contentsGravity = .resizeAspect
                tileLayer.cornerRadius = 0
                tileLayer.borderWidth = 0
            } else {
                tileLayer.contentsGravity = .resizeAspectFill
                tileLayer.cornerRadius = cornerRadius
                tileLayer.borderWidth = borderWidth
            }
        }

        private func advanceRainfall(dt: CGFloat) {
            guard dt > 0, !tiles.isEmpty, bounds.height > 0 else { return }

            // Track highest Y per (plane, columnIndex) so wrapped tiles always stack cleanly above the column.
            var highestYByColumn: [Int: CGFloat] = [:]
            for idx in tiles.indices {
                tiles[idx].y -= tiles[idx].speed * dt
                let colKey = tiles[idx].plane * 1000 + tiles[idx].columnIndex
                highestYByColumn[colKey] = max(highestYByColumn[colKey] ?? -CGFloat.greatestFiniteMagnitude, tiles[idx].y)
            }

            for idx in tiles.indices {
                let halfSize = tiles[idx].size * 0.5
                if tiles[idx].y < -halfSize - 16 {
                    let colKey = tiles[idx].plane * 1000 + tiles[idx].columnIndex
                    let topInColumn = highestYByColumn[colKey] ?? bounds.height
                    let resetY = max(bounds.height + halfSize, topInColumn + tiles[idx].size + tiles[idx].gapAbove)
                    tiles[idx].y = resetY
                    highestYByColumn[colKey] = resetY

                    applyAsset(
                        nextRainfallAsset(),
                        to: tiles[idx].layer,
                        cornerRadius: tiles[idx].cornerRadius,
                        borderWidth: tiles[idx].borderWidth
                    )
                }
                tiles[idx].layer.position.y = tiles[idx].y
            }
        }

        // MARK: - Oscilloscope Path

        private func updatePath() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            applyWaveformPath()
            CATransaction.commit()
        }

        private func applyWaveformPath() {
            let path = CGMutablePath()
            let left = bounds.width * 0.06
            let width = bounds.width * 0.88
            let middle = bounds.midY
            let amplitude = bounds.height * 0.36
            if trace.count > 1 {
                for (index, value) in trace.enumerated() {
                    let finite = value.isFinite ? CGFloat(value) : 0
                    let point = NSPoint(
                        x: left + CGFloat(index) * width / CGFloat(trace.count - 1),
                        y: middle + max(-1, min(1, finite * gain)) * amplitude
                    )
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
            } else {
                path.move(to: NSPoint(x: left, y: middle))
                path.addLine(to: NSPoint(x: left + width, y: middle))
            }
            waveformGlowMaskLayer.path = path
            waveformCoreMaskLayer.path = path
        }
    }
}
