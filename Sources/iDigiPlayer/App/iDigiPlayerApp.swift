import SwiftUI
import AppKit

@main
public struct iDigiPlayerApp: App {
    @Environment(\.openWindow) private var openWindow
    @AppStorage("com.iDigiPlayer.appPlayerMode") private var playerMode: AppPlayerMode = .digitalLibrary
    @AppStorage(AppThemeDefaults.christmasThemeKey) private var christmasThemeEnabled: Bool = false

    @StateObject private var visualizerController = VisualizerWindowController()
    @StateObject private var tutorialController = AppTutorialController()
    @StateObject private var updateManager = AppUpdateManager()
    @StateObject private var aboutController = AboutWindowController()

    @StateObject private var driveManager: OpticalDriveManager
    @StateObject private var detector: AudioCDDetector
    @StateObject private var playback: AudioPlaybackController
    @StateObject private var localLibrary: LocalMusicLibraryManager
    @StateObject private var digitalEngine: DigitalAudioPlayerEngine
    @StateObject private var navidromeManager: NavidromeServerManager

    public init() {
        AppThemeDefaults.syncSeasonalThemeIfNeeded()
        let driveMgr = OpticalDriveManager()
        let cdDetector = AudioCDDetector()
        let cdPlayback = AudioPlaybackController()
        let localLib = LocalMusicLibraryManager()
        let digital = DigitalAudioPlayerEngine()
        let navidrome = NavidromeServerManager()
        navidrome.registerIfConfigured(on: digital)

        // Ensure mutual audio exclusion between Optical CD Deck and Digital Library Engine.
        cdPlayback.onPlaybackStarted = { [weak digital] in
            if digital?.playbackState == .playing {
                digital?.pause()
            }
        }
        digital.onPlaybackStarted = { [weak cdPlayback] in
            if cdPlayback?.playbackState == .playing {
                cdPlayback?.pause()
            }
            cdPlayback?.releasePinnedRAMCacheIfIdle()
        }

        _driveManager = StateObject(wrappedValue: driveMgr)
        _detector = StateObject(wrappedValue: cdDetector)
        _playback = StateObject(wrappedValue: cdPlayback)
        _localLibrary = StateObject(wrappedValue: localLib)
        _digitalEngine = StateObject(wrappedValue: digital)
        _navidromeManager = StateObject(wrappedValue: navidrome)
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    private var activeIsPlaying: Bool {
        playerMode == .opticalCD
            ? playback.playbackState == .playing
            : digitalEngine.playbackState == .playing
    }

    private var activeIsMuted: Bool {
        playerMode == .opticalCD ? playback.isMuted : digitalEngine.isMuted
    }

    public var body: some Scene {
        WindowGroup {
            ContentView(
                driveManager: driveManager,
                detector: detector,
                playback: playback,
                localLibrary: localLibrary,
                digitalEngine: digitalEngine,
                navidromeManager: navidromeManager,
                playerMode: $playerMode,
                tutorialController: tutorialController
            )
            .onChange(of: playerMode) { _, mode in
                tutorialController.handlePlayerModeChange(mode)
                if mode == .digitalLibrary {
                    playback.pause()
                    playback.releasePinnedRAMCacheIfIdle()
                }
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultSize(width: 480, height: 840)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About iDigiPlayer") {
                    aboutController.show()
                }
            }

            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    updateManager.checkForUpdates()
                }
                .disabled(!updateManager.canCheckForUpdates)
            }

            CommandGroup(before: .sidebar) {
                Button(visualizerController.isOpen ? "Hide Visualizer" : "Show Visualizer") {
                    visualizerController.toggle(
                        detector: detector,
                        playback: playback,
                        localLibrary: localLibrary,
                        digitalEngine: digitalEngine,
                        navidromeManager: navidromeManager
                    )
                }
                .keyboardShortcut("t", modifiers: .command)

                Button("Visualizer Settings…") {
                    openWindow(id: "visualizer-settings")
                }
                .keyboardShortcut(visualizerController.isOpen ? KeyboardShortcut("?", modifiers: .command) : nil)

                Divider()

                Toggle("CD Deck", isOn: Binding(
                    get: { playerMode == .opticalCD },
                    set: { if $0 { playerMode = .opticalCD } }
                ))
                .keyboardShortcut("1", modifiers: .command)

                Toggle("Digital Library", isOn: Binding(
                    get: { playerMode == .digitalLibrary },
                    set: { if $0 { playerMode = .digitalLibrary } }
                ))
                .keyboardShortcut("2", modifiers: .command)

                Divider()
            }

            CommandGroup(after: .help) {
                Button("App Tutorial…") {
                    tutorialController.replay { mode in
                        playerMode = mode
                    }
                }
            }

            CommandMenu("Playback") {
                Button(activeIsPlaying ? "Pause" : "Play") {
                    if playerMode == .opticalCD {
                        playback.togglePlayPause()
                    } else {
                        digitalEngine.togglePlayPause()
                    }
                }
                .keyboardShortcut("p", modifiers: .command)

                Button("Stop") {
                    if playerMode == .opticalCD {
                        playback.stop()
                    } else {
                        digitalEngine.stop()
                    }
                }
                .keyboardShortcut(".", modifiers: .command)

                Divider()

                Button("Next Track") {
                    if playerMode == .opticalCD {
                        playback.nextTrack()
                    } else {
                        digitalEngine.nextTrack()
                    }
                }
                .keyboardShortcut(.rightArrow, modifiers: .command)

                Button("Previous Track") {
                    if playerMode == .opticalCD {
                        playback.previousTrack()
                    } else {
                        digitalEngine.previousTrack()
                    }
                }
                .keyboardShortcut(.leftArrow, modifiers: .command)

                Button("Scrub Forward 5s") {
                    if playerMode == .opticalCD {
                        playback.scrub(by: KeyboardControlMapper.defaultScrubStep)
                    } else {
                        digitalEngine.scrub(by: KeyboardControlMapper.defaultScrubStep)
                    }
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])

                Button("Scrub Backward 5s") {
                    if playerMode == .opticalCD {
                        playback.scrub(by: -KeyboardControlMapper.defaultScrubStep)
                    } else {
                        digitalEngine.scrub(by: -KeyboardControlMapper.defaultScrubStep)
                    }
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])

                Divider()

                Button("Increase Volume") {
                    if playerMode == .opticalCD {
                        playback.adjustVolume(by: KeyboardControlMapper.defaultVolumeStep)
                    } else {
                        digitalEngine.adjustVolume(by: KeyboardControlMapper.defaultVolumeStep)
                    }
                }
                .keyboardShortcut(.upArrow, modifiers: .command)

                Button("Decrease Volume") {
                    if playerMode == .opticalCD {
                        playback.adjustVolume(by: -KeyboardControlMapper.defaultVolumeStep)
                    } else {
                        digitalEngine.adjustVolume(by: -KeyboardControlMapper.defaultVolumeStep)
                    }
                }
                .keyboardShortcut(.downArrow, modifiers: .command)

                Button(activeIsMuted ? "Unmute" : "Mute") {
                    if playerMode == .opticalCD {
                        playback.toggleMute()
                    } else {
                        digitalEngine.toggleMute()
                    }
                }
                .keyboardShortcut("m", modifiers: [.command, .option])

                Divider()

                Button("Scan for Discs") {
                    detector.scanMountedVolumes(forceReload: true)
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("Eject Disc") {
                    let volumeURL = detector.mountedVolumeURL
                    playback.purgeCacheForEject()
                    detector.clearDisc()
                    driveManager.ejectPrimaryDrive(mountedVolumeURL: volumeURL)
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(driveManager.isEjecting)
            }
        }

        Window("Visualizer Settings", id: "visualizer-settings") {
            VisualizerSettingsView()
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Settings {
            SettingsView(
                driveManager: driveManager,
                detector: detector,
                playback: playback,
                localLibrary: localLibrary,
                digitalEngine: digitalEngine,
                navidrome: navidromeManager,
                updateManager: updateManager,
                onReplayTutorial: {
                    tutorialController.replay { mode in
                        playerMode = mode
                    }
                }
            )
        }
    }
}

@MainActor
private final class AboutWindowController: ObservableObject {
    private var window: NSWindow?

    func show() {
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(rootView: AboutView())
        let win = NSWindow(contentViewController: hosting)
        win.title = "About iDigiPlayer"
        win.styleMask = [.titled, .closable]
        win.isReleasedWhenClosed = false
        win.isExcludedFromWindowsMenu = true
        win.setContentSize(NSSize(width: 320, height: 300))
        win.center()
        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct AboutView: View {
    private var versionSummary: String {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let buildNumber = info?["CFBundleVersion"] as? String
        if let buildNumber, !buildNumber.isEmpty {
            return "Version \(shortVersion) (\(buildNumber))"
        }
        return "Version \(shortVersion)"
    }

    var body: some View {
        VStack(spacing: 14) {
            if let icon = NSApplication.shared.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 88, height: 88)
            }

            VStack(spacing: 4) {
                Text("iDigiPlayer")
                    .font(.title2.weight(.semibold))

                Text(versionSummary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Text("Native macOS Audio CD & Digital Hi-Fi Player")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Divider()
                .padding(.horizontal, 12)

            VStack(spacing: 6) {
                Text("Made by moltas-su")
                    .font(.callout.weight(.medium))

                if let repoURL = URL(string: "https://github.com/Moltas-su/iDigiPlayer") {
                    Link("github.com/Moltas-su/iDigiPlayer", destination: repoURL)
                        .font(.caption)
                }

                Text("Licensed under the MIT License")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .frame(width: 320)
    }
}
