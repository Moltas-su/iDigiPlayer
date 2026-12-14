import SwiftUI
import AppKit

/// A uniformly scaled vertical hi-fi console with an LCD above the mechanism
/// and controls embedded in its continuous lower aluminum wing.
public struct ContentView: View {
    @ObservedObject var driveManager: OpticalDriveManager
    @ObservedObject var detector: AudioCDDetector
    @ObservedObject var playback: AudioPlaybackController
    @ObservedObject var localLibrary: LocalMusicLibraryManager
    @ObservedObject var digitalEngine: DigitalAudioPlayerEngine
    @ObservedObject var navidromeManager: NavidromeServerManager
    @Binding var playerMode: AppPlayerMode
    @ObservedObject var tutorialController: AppTutorialController

    private static let opticalMinSize = CGSize(width: 440, height: 760)
    private static let digitalMinSize = CGSize(width: 1100, height: 760)

    @StateObject private var directEntry = DirectTrackEntryController()
    @StateObject private var keyboardMonitor = KeyboardControlMonitor()
    @StateObject private var opticalArtworkPool = VisualizerLibraryArtworkPool()
    @State private var localAmbientBackdrop: NSImage?
    @State private var customBackdropImage: NSImage?
    @State private var hostWindow: NSWindow?

    @AppStorage(OpticalBackdropDefaults.presetKey) private var backdropPreset: OpticalDeckBackgroundPreset = .default
    @AppStorage(OpticalBackdropDefaults.customModeKey) private var customBackdropMode: OpticalCustomBackgroundMode = .color
    @AppStorage(OpticalBackdropDefaults.customColorRedKey) private var customColorRed: Double = OpticalBackdropColor.defaultCustom.red
    @AppStorage(OpticalBackdropDefaults.customColorGreenKey) private var customColorGreen: Double = OpticalBackdropColor.defaultCustom.green
    @AppStorage(OpticalBackdropDefaults.customColorBlueKey) private var customColorBlue: Double = OpticalBackdropColor.defaultCustom.blue
    @AppStorage(OpticalBackdropDefaults.customImageFitKey) private var customImageFit: OpticalCustomImageFitMode = .fill
    @AppStorage(OpticalBackdropDefaults.customImageDimmingKey) private var customImageDimming: Double = 0.25
    @AppStorage(OpticalBackdropDefaults.customImageRevisionKey) private var customImageRevision: Int = 0
    @AppStorage(AppThemeDefaults.christmasThemeKey) private var christmasThemeEnabled: Bool = false

    public init(
        driveManager: OpticalDriveManager,
        detector: AudioCDDetector,
        playback: AudioPlaybackController,
        localLibrary: LocalMusicLibraryManager,
        digitalEngine: DigitalAudioPlayerEngine,
        navidromeManager: NavidromeServerManager,
        playerMode: Binding<AppPlayerMode>,
        tutorialController: AppTutorialController
    ) {
        self.driveManager = driveManager
        self.detector = detector
        self.playback = playback
        self.localLibrary = localLibrary
        self.digitalEngine = digitalEngine
        self.navidromeManager = navidromeManager
        self._playerMode = playerMode
        self.tutorialController = tutorialController
    }

    public var body: some View {
        VStack(spacing: 0) {
            if playerMode == .opticalCD {
                GeometryReader { geo in
                    let isWidescreen = geo.size.width >= DeckMetrics.widescreenBreakpoint
                    let layout = HardwareDeckLayout(
                        availableSize: geo.size,
                        hasError: playback.errorMessage != nil
                    )
                    let isDiscPresent = detector.isDiscDetected || !detector.tracks.isEmpty

                    HStack(alignment: .top, spacing: layout.wingSpacing) {
                        if isWidescreen {
                            HiFiLeftWingView(
                                currentTime: playback.currentTime,
                                duration: playback.duration > 0 ? playback.duration : (playback.currentTrack?.duration ?? 0),
                                track: playback.currentTrack,
                                peaks: playback.currentTrackPeaks,
                                isDiscDetected: isDiscPresent,
                                isChristmasTheme: christmasThemeEnabled,
                                onSeek: { targetTime in
                                    playback.seek(to: targetTime)
                                }
                            )
                            .equatable()
                            .tutorialTarget(.cdLeftWing)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                        }
                        OpticalHardwareDeckView(
                            directEntryBuffer: $directEntry.buffer,
                            currentTrackNumber: playback.currentTrackIndex,
                            tracks: detector.tracks,
                            trackTitle: playback.currentTrack?.title ?? "",
                            engineMode: playback.engineMode,
                            isDriveSpunDown: playback.isDriveSpunDown,
                            isDiscDetected: detector.isDiscDetected,
                            discTitle: detector.discTitle,
                            discArtwork: detector.discArtwork,
                            mountedVolumeURL: detector.mountedVolumeURL,
                            ramCacheProgress: playback.ramCacheProgress,
                            ramBytesAllocated: playback.ramBytesAllocated,
                            reportedHardwareSpeedKBps: playback.reportedHardwareSpeedKBps,
                            reportedHardwareSpeedX: playback.reportedHardwareSpeedX,
                            formattedReadSpeed: playback.formattedReadSpeed,
                            isBuffering: playback.isBuffering,
                            playbackState: playback.playbackState,
                            currentTime: playback.currentTime,
                            duration: playback.duration > 0 ? playback.duration : (playback.currentTrack?.duration ?? 0),
                            formattedCurrentTime: playback.formattedCurrentTime,
                            cachedTrackIDs: playback.cachedTrackIDs,
                            isEjecting: driveManager.isEjecting,
                            bayLightIntensity: bayLightIntensity,
                            errorMessage: playback.errorMessage,
                            isChristmasTheme: christmasThemeEnabled,
                            onSeek: { playback.seek(to: $0) },
                            onSelectTrack: { playback.selectTrack(at: $0, autoPlay: true) },
                            onPrevious: { playback.previousTrack() },
                            onPlay: { playback.play() },
                            onPause: { playback.pause() },
                            onStop: { playback.stop() },
                            onNext: { playback.nextTrack() },
                            onLoad: { handleLoad() },
                            onEject: { handleEject() },
                            onCycleMode: { cycleEngineMode() },
                            onDigitPress: { digit in
                                directEntry.pressDigit(digit, totalTracksCount: detector.tracks.count) { trackIndex in
                                    playback.selectTrack(at: trackIndex, autoPlay: true)
                                }
                            },
                            onClearDirectEntry: { directEntry.clear() }
                        )
                        .equatable()
                        .frame(width: DeckMetrics.deckWidth, height: layout.baseSize.height, alignment: .top)
                        if isWidescreen {
                            HiFiRightWingView(
                                isDiscDetected: isDiscPresent,
                                isPlaying: playback.playbackState == .playing,
                                playback: playback,
                                outputDeviceName: playback.outputDeviceName,
                                sampleSliceProvider: { windowSec, count in
                                    playback.currentOscilloscopeSlice(windowSeconds: windowSec, pointCount: count)
                                },
                                onAppearRefreshOutput: {
                                    playback.refreshOutputDeviceName()
                                },
                                isChristmasTheme: christmasThemeEnabled
                            )
                            .equatable()
                            .tutorialTarget(.cdRightWing)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .frame(width: layout.baseSize.width, height: layout.baseSize.height)
                    // Ambient hardware light sits behind all three modules (never clipped
                    // and never washing over the opaque wings) so it spills onto the backdrop.
                    .background(alignment: .top) {
                        AmbientHardwareLightingView(
                            bayLightIntensity: bayLightIntensity,
                            isChristmasTheme: christmasThemeEnabled
                        )
                        .equatable()
                    }
                    .scaleEffect(layout.scale, anchor: .center)
                    .frame(
                        width: layout.baseSize.width * layout.scale,
                        height: layout.baseSize.height * layout.scale,
                        alignment: .center
                    )
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
                    .animation(.spring(response: 0.45, dampingFraction: 0.8), value: isWidescreen)
                }
            } else {
                DigitalPlayerView(
                    localLibrary: localLibrary,
                    digitalEngine: digitalEngine,
                    navidrome: navidromeManager,
                    playerMode: $playerMode
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            WindowAccessor { window in
                guard let window else { return }
                if hostWindow !== window {
                    hostWindow = window
                }
                syncWindowConstraints(for: playerMode, on: window)
                keyboardMonitor.start(
                    window: window,
                    hasDirectEntry: { !directEntry.buffer.isEmpty },
                    onCommand: { command in
                        handleKeyboardCommand(command)
                    }
                )
            }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)

            FrostedWindowBackdrop().ignoresSafeArea()

            if playerMode == .opticalCD {
                OpticalDeckBackdropView(
                    preset: backdropPreset,
                    customMode: customBackdropMode,
                    customColor: customBackdropColor,
                    customImage: customBackdropImage,
                    customImageFit: customImageFit,
                    customImageDimming: customImageDimming,
                    activeAlbumBackdrop: activeAmbientBackdrop,
                    rainfallCovers: opticalArtworkPool.covers,
                    rainfallDiscs: opticalArtworkPool.discs,
                    rainfallVersion: opticalArtworkPool.version,
                    isChristmasTheme: christmasThemeEnabled
                )
                .equatable()
            } else {
                BrushedAluminumSurface(cornerRadius: 0, isDarkAnodized: false, isChristmasTheme: christmasThemeEnabled)
                    .ignoresSafeArea()
            }
        }
        .overlay {
            if christmasThemeEnabled {
                WindowSnowfallOverlayView(isEnabled: true)
                    .allowsHitTesting(false)
                    .ignoresSafeArea()
            }
        }
        .environment(\.christmasThemeEnabled, christmasThemeEnabled)
        .overlay(alignment: .top) {
            if playerMode == .opticalCD {
                Rectangle().fill(Color.white.opacity(0.18)).frame(height: 1)
                    .allowsHitTesting(false)
                    .ignoresSafeArea()
            }
        }
        .overlay(alignment: .bottom) {
            if playerMode == .opticalCD {
                Rectangle().fill(Color.black.opacity(0.6)).frame(height: 1)
                    .allowsHitTesting(false)
                    .ignoresSafeArea()
            }
        }
        .frame(
            minWidth: playerMode == .digitalLibrary ? Self.digitalMinSize.width : Self.opticalMinSize.width,
            idealWidth: playerMode == .digitalLibrary ? 1120 : 480,
            minHeight: playerMode == .digitalLibrary ? Self.digitalMinSize.height : Self.opticalMinSize.height,
            idealHeight: 840
        )
        .onChange(of: playerMode) { _, newMode in
            if let hostWindow {
                syncWindowConstraints(for: newMode, on: hostWindow)
            }
        }
        .onReceive(detector.$tracks) { newTracks in
            playback.setTracks(newTracks, autoSelectFirst: true)
        }
        .task(id: digitalEngine.currentTrack?.localArtworkURL) {
            guard let url = digitalEngine.currentTrack?.localArtworkURL else {
                localAmbientBackdrop = nil
                return
            }
            localAmbientBackdrop = await Task.detached(priority: .utility) {
                CDOnlineArtworkService.renderLocalAmbientBackdrop(from: url)
            }.value
        }
        .task(id: opticalRainfallPoolToken) {
            guard playerMode == .opticalCD, backdropPreset == .albumRainfall else {
                opticalArtworkPool.clear()
                return
            }
            opticalArtworkPool.startLoading(
                localLibrary: localLibrary,
                navidromeManager: navidromeManager,
                detector: detector
            )
        }
        .task(id: opticalCustomImageToken) {
            guard playerMode == .opticalCD,
                  backdropPreset == .custom,
                  customBackdropMode == .image else {
                customBackdropImage = nil
                return
            }
            let rev = customImageRevision
            customBackdropImage = await Task.detached(priority: .userInitiated) {
                CustomBackdropImageStore.shared.loadImage(revision: rev)
            }.value
        }
        .overlayPreferenceValue(TutorialTargetPreferenceKey.self) { targetAnchors in
            if tutorialController.isPresented {
                AppTutorialOverlay(
                    controller: tutorialController,
                    targetAnchors: targetAnchors,
                    onSetPlayerMode: { mode in
                        playerMode = mode
                    }
                )
            }
        }
        .onAppear {
            tutorialController.startIfFirstLaunch { mode in
                playerMode = mode
            }
        }
        .onDisappear {
            keyboardMonitor.stop()
            directEntry.clear()
        }
    }

    private var customBackdropColor: OpticalBackdropColor {
        OpticalBackdropColor(red: customColorRed, green: customColorGreen, blue: customColorBlue)
    }

    private var opticalRainfallPoolToken: String {
        let active = (playerMode == .opticalCD && backdropPreset == .albumRainfall)
        guard active else { return "inactive" }
        return "active|\(localLibrary.albums.count)|\(navidromeManager.albums.count)|\(detector.discID ?? "")|\(detector.albumFrontCover != nil)|\(detector.discArtwork != nil)"
    }

    private var opticalCustomImageToken: String {
        let active = (playerMode == .opticalCD && backdropPreset == .custom && customBackdropMode == .image)
        return active ? "active|\(customImageRevision)" : "inactive"
    }

    private var activeAmbientBackdrop: NSImage? {
        switch playerMode {
        case .opticalCD:
            return detector.albumCoverBackdrop
        case .digitalLibrary:
            if let track = digitalEngine.currentTrack {
                switch track.source {
                case .navidrome:
                    if let playingBackdrop = navidromeManager.albumBackdrops[track.albumID] {
                        return playingBackdrop
                    }
                case .local:
                    return localLibrary.customBackdrops[track.albumID] ?? localAmbientBackdrop
                }
            }
            return nil
        }
    }

    // Use existing published state; illumination never polls the optical hardware.
    private var bayLightIntensity: Double {
        detector.isDiscDetected && driveManager.primaryDrive?.isTrayOpen != true && !driveManager.isEjecting ? 1 : 0.3
    }

    // MARK: - Actions

    private func handleKeyboardCommand(_ command: KeyboardCommand) {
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
            directEntry.clear()
            playback.stop()
        case .nextTrack:
            directEntry.clear()
            playback.nextTrack()
        case .previousTrack:
            directEntry.clear()
            playback.previousTrack()
        case .scrub(let seconds):
            playback.scrub(by: seconds)
        case .adjustVolume(let delta):
            playback.adjustVolume(by: delta)
        case .toggleMute:
            playback.toggleMute()
        case .directTrackDigit(let digit):
            directEntry.pressDigit(digit, totalTracksCount: detector.tracks.count) { trackIndex in
                playback.selectTrack(at: trackIndex, autoPlay: true)
            }
        case .commitDirectTrack:
            directEntry.commitOrPlay(
                totalTracksCount: detector.tracks.count,
                onSelectTrack: { trackIndex in
                    playback.selectTrack(at: trackIndex, autoPlay: true)
                },
                onPlay: {
                    playback.play()
                }
            )
        case .deleteDirectTrackDigit:
            directEntry.deleteLastDigit(totalTracksCount: detector.tracks.count) { trackIndex in
                playback.selectTrack(at: trackIndex, autoPlay: true)
            }
        case .cancelDirectTrack:
            directEntry.clear()
        }
    }

    private func cycleEngineMode() {
        switch playback.engineMode {
        case .standard:
            playback.engineMode = .hiFi
        case .hiFi:
            playback.engineMode = .ultraHiFi
        case .ultraHiFi:
            playback.engineMode = .standard
        }
    }

    /// SCAN: rescan the drive and load a newly mounted disc's TOC.
    private func handleLoad() {
        detector.scanMountedVolumes(forceReload: true)
    }

    private func syncWindowConstraints(for mode: AppPlayerMode, on window: NSWindow) {
        TrafficLightChromeConfigurator.configure(window: window)
        if !window.styleMask.contains(.fullScreen) {
            window.backgroundColor = NSColor(white: 0.23, alpha: 1.0)
        }
        let requestedMin = mode == .digitalLibrary ? Self.digitalMinSize : Self.opticalMinSize
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame
        let maxAllowedW = visible.map { max(Self.opticalMinSize.width, $0.width) } ?? requestedMin.width
        let maxAllowedH = visible.map { max(Self.opticalMinSize.height, $0.height) } ?? requestedMin.height
        let clampedMin = CGSize(
            width: min(requestedMin.width, maxAllowedW),
            height: min(requestedMin.height, maxAllowedH)
        )

        if abs(window.contentMinSize.width - clampedMin.width) > 0.5 ||
            abs(window.contentMinSize.height - clampedMin.height) > 0.5 {
            window.contentMinSize = clampedMin
        }

        guard mode == .digitalLibrary, !window.styleMask.contains(.fullScreen) else { return }
        let currentContent = window.contentRect(forFrameRect: window.frame).size
        guard currentContent.width + 0.5 < clampedMin.width ||
                currentContent.height + 0.5 < clampedMin.height else {
            return
        }

        let desiredContent = CGSize(
            width: max(currentContent.width, clampedMin.width),
            height: max(currentContent.height, clampedMin.height)
        )
        var newFrame = window.frameRect(forContentRect: NSRect(origin: .zero, size: desiredContent))
        newFrame.origin.x = window.frame.midX - newFrame.width / 2
        newFrame.origin.y = window.frame.maxY - newFrame.height
        if let visible {
            newFrame.origin.x = min(max(newFrame.origin.x, visible.minX), visible.maxX - newFrame.width)
            newFrame.origin.y = min(max(newFrame.origin.y, visible.minY), visible.maxY - newFrame.height)
        }
        window.setFrame(newFrame, display: true, animate: true)
    }

    /// EJECT: clean stop, RAM purge, unmount, then physical tray eject.
    private func handleEject() {
        let volumeURL = detector.mountedVolumeURL
        playback.purgeCacheForEject()
        detector.clearDisc()
        driveManager.ejectPrimaryDrive(mountedVolumeURL: volumeURL)
    }
}

/// Canonical deck geometry shared by the views and the fit computation.
enum DeckMetrics {
    /// Canonical permanent height of the Retro LCD display.
    static let lcdHeight: CGFloat = RetroLCDDisplayView.canonicalHeight
    static let widescreenBreakpoint: CGFloat = 860
    static let wingWidth: CGFloat = 252
    static let wingHeight: CGFloat = 750
    static let wingSpacing: CGFloat = 18
    static let maxWingSpacing: CGFloat = 180
    static let rackWidth: CGFloat = deckWidth + 2 * (wingWidth + wingSpacing)
    static let deckWidth: CGFloat = 390
    static let wellScale: CGFloat = deckWidth / BeoCDWellView.canvasSize.width
    // The original 68pt bottom bridge becomes the extended control wing.
    static let mechanismHeight: CGFloat = (BeoCDWellView.canvasSize.height - 68) * wellScale
    static let controlHeight: CGFloat = baseHeight - lcdHeight - moduleSpacing - mechanismHeight
    static let moduleSpacing: CGFloat = 14
    static let errorBannerHeight: CGFloat = 54
    static let baseHeight: CGFloat = 750
    static let minimumScale: CGFloat = 0.85
    static let maximumScale: CGFloat = 2.6
}

/// Canonical module geometry stays fixed; excess horizontal space in widescreen/4K
/// expands `wingSpacing` so the left and right displays spread outward with breathing room.
struct HardwareDeckLayout {
    let baseSize: CGSize
    let scale: CGFloat
    let wingSpacing: CGFloat

    init(availableSize: CGSize, isListOpen: Bool = true, hasError: Bool) {
        let baseHeight = DeckMetrics.baseHeight + (hasError ? DeckMetrics.errorBannerHeight : 0)
        let isWidescreen = availableSize.width >= DeckMetrics.widescreenBreakpoint
        let minWidth = isWidescreen ? DeckMetrics.rackWidth : DeckMetrics.deckWidth

        let availableWidth = max(1, availableSize.width - 48)
        let availableHeight = max(1, availableSize.height - 36)
        let fitScale = min(availableWidth / minWidth, availableHeight / baseHeight)
        let resolvedScale = min(max(fitScale, DeckMetrics.minimumScale), DeckMetrics.maximumScale)
        self.scale = resolvedScale

        if isWidescreen {
            let maxCanvasWidth = availableWidth / resolvedScale
            let extraCanvasWidth = max(0, maxCanvasWidth - minWidth)
            // Allocate 65% of excess horizontal canvas width to separating the 3 modules
            // (32.5% per gap) and leave 35% as balanced outer margins on the far left/right.
            let expandedSpacing = DeckMetrics.wingSpacing + (extraCanvasWidth * 0.65) / 2.0
            let clampedSpacing = min(DeckMetrics.maxWingSpacing, max(DeckMetrics.wingSpacing, expandedSpacing))
            self.wingSpacing = clampedSpacing
            let dynamicRackWidth = DeckMetrics.deckWidth + 2 * (DeckMetrics.wingWidth + clampedSpacing)
            self.baseSize = CGSize(width: dynamicRackWidth, height: baseHeight)
        } else {
            self.wingSpacing = 0
            self.baseSize = CGSize(width: DeckMetrics.deckWidth, height: baseHeight)
        }
    }

    init(availableSize: CGSize, hasError: Bool) {
        self.init(availableSize: availableSize, isListOpen: true, hasError: hasError)
    }
}

private struct OpticalHardwareDeckView: View, Equatable {
    private let entrySnapshot: String
    @Binding var directEntryBuffer: String

    let currentTrackNumber: Int
    let tracks: [AudioCDTrack]
    let trackTitle: String
    let engineMode: OpticalEngineMode
    let isDriveSpunDown: Bool
    let isDiscDetected: Bool
    let discTitle: String
    let discArtwork: NSImage?
    let mountedVolumeURL: URL?
    let ramCacheProgress: Double
    let ramBytesAllocated: Int64
    let reportedHardwareSpeedKBps: UInt16
    let reportedHardwareSpeedX: Double
    let formattedReadSpeed: String
    let isBuffering: Bool
    let playbackState: PlaybackState
    let currentTime: TimeInterval
    let duration: TimeInterval
    let formattedCurrentTime: String
    let cachedTrackIDs: Set<Int>
    let isEjecting: Bool
    let bayLightIntensity: Double
    let errorMessage: String?
    let isChristmasTheme: Bool

    let onSeek: (TimeInterval) -> Void
    let onSelectTrack: (Int) -> Void
    let onPrevious: () -> Void
    let onPlay: () -> Void
    let onPause: () -> Void
    let onStop: () -> Void
    let onNext: () -> Void
    let onLoad: () -> Void
    let onEject: () -> Void
    let onCycleMode: () -> Void
    let onDigitPress: (Int) -> Void
    let onClearDirectEntry: () -> Void

    init(
        directEntryBuffer: Binding<String>,
        currentTrackNumber: Int,
        tracks: [AudioCDTrack],
        trackTitle: String,
        engineMode: OpticalEngineMode,
        isDriveSpunDown: Bool,
        isDiscDetected: Bool,
        discTitle: String,
        discArtwork: NSImage?,
        mountedVolumeURL: URL?,
        ramCacheProgress: Double,
        ramBytesAllocated: Int64,
        reportedHardwareSpeedKBps: UInt16,
        reportedHardwareSpeedX: Double,
        formattedReadSpeed: String,
        isBuffering: Bool,
        playbackState: PlaybackState,
        currentTime: TimeInterval,
        duration: TimeInterval,
        formattedCurrentTime: String,
        cachedTrackIDs: Set<Int>,
        isEjecting: Bool,
        bayLightIntensity: Double,
        errorMessage: String?,
        isChristmasTheme: Bool = false,
        onSeek: @escaping (TimeInterval) -> Void,
        onSelectTrack: @escaping (Int) -> Void,
        onPrevious: @escaping () -> Void,
        onPlay: @escaping () -> Void,
        onPause: @escaping () -> Void,
        onStop: @escaping () -> Void,
        onNext: @escaping () -> Void,
        onLoad: @escaping () -> Void,
        onEject: @escaping () -> Void,
        onCycleMode: @escaping () -> Void,
        onDigitPress: @escaping (Int) -> Void,
        onClearDirectEntry: @escaping () -> Void
    ) {
        self.entrySnapshot = directEntryBuffer.wrappedValue
        self._directEntryBuffer = directEntryBuffer
        self.currentTrackNumber = currentTrackNumber
        self.tracks = tracks
        self.trackTitle = trackTitle
        self.engineMode = engineMode
        self.isDriveSpunDown = isDriveSpunDown
        self.isDiscDetected = isDiscDetected
        self.discTitle = discTitle
        self.discArtwork = discArtwork
        self.mountedVolumeURL = mountedVolumeURL
        self.ramCacheProgress = ramCacheProgress
        self.ramBytesAllocated = ramBytesAllocated
        self.reportedHardwareSpeedKBps = reportedHardwareSpeedKBps
        self.reportedHardwareSpeedX = reportedHardwareSpeedX
        self.formattedReadSpeed = formattedReadSpeed
        self.isBuffering = isBuffering
        self.playbackState = playbackState
        self.currentTime = currentTime
        self.duration = duration
        self.formattedCurrentTime = formattedCurrentTime
        self.cachedTrackIDs = cachedTrackIDs
        self.isEjecting = isEjecting
        self.bayLightIntensity = bayLightIntensity
        self.errorMessage = errorMessage
        self.isChristmasTheme = isChristmasTheme
        self.onSeek = onSeek
        self.onSelectTrack = onSelectTrack
        self.onPrevious = onPrevious
        self.onPlay = onPlay
        self.onPause = onPause
        self.onStop = onStop
        self.onNext = onNext
        self.onLoad = onLoad
        self.onEject = onEject
        self.onCycleMode = onCycleMode
        self.onDigitPress = onDigitPress
        self.onClearDirectEntry = onClearDirectEntry
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entrySnapshot == rhs.entrySnapshot &&
        lhs.currentTrackNumber == rhs.currentTrackNumber &&
        lhs.tracks == rhs.tracks &&
        lhs.trackTitle == rhs.trackTitle &&
        lhs.engineMode == rhs.engineMode &&
        lhs.isDriveSpunDown == rhs.isDriveSpunDown &&
        lhs.isDiscDetected == rhs.isDiscDetected &&
        lhs.discTitle == rhs.discTitle &&
        lhs.discArtwork === rhs.discArtwork &&
        lhs.mountedVolumeURL == rhs.mountedVolumeURL &&
        abs(lhs.ramCacheProgress - rhs.ramCacheProgress) < 0.002 &&
        lhs.ramBytesAllocated == rhs.ramBytesAllocated &&
        lhs.reportedHardwareSpeedKBps == rhs.reportedHardwareSpeedKBps &&
        lhs.reportedHardwareSpeedX == rhs.reportedHardwareSpeedX &&
        lhs.formattedReadSpeed == rhs.formattedReadSpeed &&
        lhs.isBuffering == rhs.isBuffering &&
        lhs.playbackState == rhs.playbackState &&
        lhs.currentTime == rhs.currentTime &&
        lhs.duration == rhs.duration &&
        lhs.formattedCurrentTime == rhs.formattedCurrentTime &&
        lhs.cachedTrackIDs == rhs.cachedTrackIDs &&
        lhs.isEjecting == rhs.isEjecting &&
        abs(lhs.bayLightIntensity - rhs.bayLightIntensity) < 0.001 &&
        lhs.errorMessage == rhs.errorMessage &&
        lhs.isChristmasTheme == rhs.isChristmasTheme
    }

    var body: some View {
        VStack(spacing: DeckMetrics.moduleSpacing) {
            // Top Section: Retro LCD seated in an 8pt brushed-silver aluminum housing
            ZStack {
                RetroLCDDisplayView(
                    currentTrackNumber: currentTrackNumber,
                    totalTracksCount: tracks.count,
                    trackTitle: trackTitle,
                    engineMode: engineMode,
                    isDriveSpunDown: isDriveSpunDown,
                    isDiscDetected: isDiscDetected || !tracks.isEmpty,
                    ramCacheProgress: ramCacheProgress,
                    reportedHardwareSpeedKBps: reportedHardwareSpeedKBps,
                    reportedHardwareSpeedX: reportedHardwareSpeedX,
                    formattedReadSpeed: formattedReadSpeed,
                    isBuffering: isBuffering,
                    playbackState: playbackState,
                    currentTime: currentTime,
                    duration: duration,
                    formattedCurrentTime: formattedCurrentTime,
                    directEntryBuffer: directEntryBuffer,
                    tracks: tracks,
                    cachedTrackIDs: cachedTrackIDs,
                    isChristmasTheme: isChristmasTheme,
                    onSeek: onSeek,
                    onSelectTrack: onSelectTrack
                )
                .equatable()
                .padding(RetroLCDDisplayView.housingInset)
            }
            .frame(width: DeckMetrics.deckWidth, height: DeckMetrics.lcdHeight)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .background {
                BrushedAluminumSurface(
                    cornerRadius: 7,
                    isDarkAnodized: false,
                    shadowColor: .black.opacity(0.5),
                    shadowRadius: 10,
                    shadowY: 6,
                    isChristmasTheme: isChristmasTheme
                )
            }
            .christmasSnowCap(isChristmasTheme, height: 10, cornerRadius: 7, seed: 41, horizontalInset: 2, topOffset: -2.5)
            .tutorialTarget(.cdMainLCD)

            VStack(spacing: 0) {
                // Replace the standalone bottom bridge with the continuous control wing.
                ZStack(alignment: .top) {
                    BeoCDWellView(
                        discTitle: discTitle,
                        isDiscPresent: isDiscDetected,
                        isPlaying: playbackState == .playing,
                        illumination: bayLightIntensity,
                        discArtwork: discArtwork,
                        isChristmasTheme: isChristmasTheme
                    )
                    .equatable()
                    .frame(height: BeoCDWellView.canvasSize.height - 68, alignment: .top)
                    .clipped()
                    .scaleEffect(DeckMetrics.wellScale, anchor: .top)
                    .frame(width: DeckMetrics.deckWidth, height: DeckMetrics.mechanismHeight, alignment: .top)
                }

                // Visor and controls are machined directly into the lower silver wing.
                BeoControlDeckView(
                    directEntryBuffer: $directEntryBuffer,
                    totalTracksCount: tracks.count,
                    playbackState: playbackState,
                    engineMode: engineMode,
                    isEjecting: isEjecting,
                    isDriveSpunDown: isDriveSpunDown,
                    driveSpeedX: reportedHardwareSpeedX,
                    ramCacheProgress: ramCacheProgress,
                    ramBytesAllocated: ramBytesAllocated,
                    illumination: bayLightIntensity,
                    isChristmasTheme: isChristmasTheme,
                    onSelectTrack: onSelectTrack,
                    onPrevious: onPrevious,
                    onPlay: onPlay,
                    onPause: onPause,
                    onStop: onStop,
                    onNext: onNext,
                    onLoad: onLoad,
                    onEject: onEject,
                    onCycleMode: onCycleMode,
                    onDigitPress: onDigitPress,
                    onClearDirectEntry: onClearDirectEntry
                )
                .equatable()
                .id(mountedVolumeURL)
                .frame(width: DeckMetrics.deckWidth, height: DeckMetrics.controlHeight)
                .tutorialTarget(.cdControlDeck)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .background {
                BrushedAluminumSurface(
                    cornerRadius: 6,
                    shadowColor: .black.opacity(0.5),
                    shadowRadius: 12,
                    shadowY: 8,
                    isChristmasTheme: isChristmasTheme
                )
            }
            .christmasSnowCap(isChristmasTheme, height: 10, cornerRadius: 6, seed: 42, horizontalInset: 2, topOffset: -2.5)

            // Error Message Banner (if any)
            if let error = errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                    Text(error)
                        .font(.caption)
                        .monospaced()
                        .lineLimit(2)
                }
                .foregroundStyle(Color(red: 1.0, green: 0.4, blue: 0.3))
                .padding(.horizontal, 12)
                .frame(height: 40)
                .frame(maxWidth: .infinity)
                .background(Color.black.opacity(0.4))
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
        }
    }
}

/// Amber CD-well spill and sage LCD downlight, positioned in rack coordinates.
private struct AmbientHardwareLightingView: View, Equatable {
    let bayLightIntensity: Double
    var isChristmasTheme: Bool = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        abs(lhs.bayLightIntensity - rhs.bayLightIntensity) < 0.001 &&
        lhs.isChristmasTheme == rhs.isChristmasTheme
    }

    var body: some View {
        let stageTop = DeckMetrics.lcdHeight + DeckMetrics.moduleSpacing
        let stageHeight = DeckMetrics.mechanismHeight + DeckMetrics.controlHeight
        let downlight = isChristmasTheme ? HiFiColors.christmasLcdDownlight : HiFiColors.lcdDownlight
        let bayReflection = isChristmasTheme ? HiFiColors.christmasBayReflection : HiFiColors.amberReflection
        let bayGlowSoft = isChristmasTheme ? HiFiColors.christmasBayGlowSoft : HiFiColors.amberGlowSoft
        ZStack(alignment: .top) {
            // Sage / festive green downlight cast below and around the LCD housing.
            RadialGradient(
                colors: [downlight.opacity(0.30), downlight.opacity(0.08), .clear],
                center: .center, startRadius: 20, endRadius: 260
            )
            .frame(width: 560, height: 300)
            .offset(y: DeckMetrics.lcdHeight - 150) // centered on the housing's lower edge
            .opacity(0.6 + 0.4 * bayLightIntensity)

            // Warm amber (or festive green in Christmas mode) spill around the CD well.
            RadialGradient(
                colors: [
                    bayReflection.opacity(0.42),
                    bayGlowSoft.opacity(0.20),
                    bayGlowSoft.opacity(0.07),
                    .clear
                ],
                center: .center, startRadius: 40, endRadius: 440
            )
            .frame(width: 900, height: 900)
            .offset(y: stageTop + DeckMetrics.mechanismHeight * 0.45 - 450)
            .opacity(bayLightIntensity)
            .frame(height: stageTop + stageHeight, alignment: .top)
        }
        .frame(width: 0, alignment: .top) // zero-width anchor at the rack center; content overflows
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(.easeInOut(duration: 0.35), value: bayLightIntensity)
    }
}
