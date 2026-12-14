import Foundation
import AVFoundation
import Combine
import CoreAudio
import AudioToolbox

/// State of the audio playback engine.
public enum PlaybackState: String, Sendable {
    case stopped = "Stopped"
    case playing = "Playing"
    case paused = "Paused"
}

/// High-responsiveness, non-blocking audio playback controller supporting three optical engine tiers:
/// - `.standard`: Live 8-second ring-buffered disc stream (minimal RAM footprint).
/// - `.hiFi`: Immediate playback (< 0.35s) + single-laser ~12x acoustic-paced background RAM cache,
///   followed by complete optical drive spin-down (0 RPM / 0 dB).
/// - `.ultraHiFi`: Immediate playback with uncapped background RAM caching.
@MainActor
public final class AudioPlaybackController: ObservableObject {

    // MARK: - Published Transport State

    public struct MasterAudioLevels: Equatable, Sendable {
        public let volume: Float
        public let softwareBoostDB: Float
        public let balance: Float
        public let isMuted: Bool

        public init(volume: Float, softwareBoostDB: Float, balance: Float, isMuted: Bool) {
            self.volume = volume
            self.softwareBoostDB = softwareBoostDB
            self.balance = balance
            self.isMuted = isMuted
        }
    }

    public let masterLevelsPublisher = CurrentValueSubject<MasterAudioLevels, Never>(
        MasterAudioLevels(volume: 1.0, softwareBoostDB: 0.0, balance: 0.0, isMuted: false)
    )

    @Published public private(set) var playbackState: PlaybackState = .stopped
    public var balance: Float = 0 {
        didSet {
            let clamped: Float = balance.isFinite ? max(-1, min(1, balance)) : 0
            if balance != clamped { balance = clamped; return }
            guard !isBatchUpdatingLevels else { return }
            playerNode.pan = clamped
            emitMasterLevels()
        }
    }
    @Published public private(set) var outputDeviceName = "System Output"
    @Published public private(set) var isBuffering: Bool = false
    @Published public private(set) var currentTrackIndex: Int = 0
    @Published public private(set) var currentTrack: AudioCDTrack?
    @Published public private(set) var currentTrackPeaks: [Float] = []
    @Published public private(set) var currentTime: TimeInterval = 0.0
    @Published public private(set) var duration: TimeInterval = 0.0
    public var volume: Float = 1.0 {
        didSet {
            let clamped: Float = volume.isFinite ? max(0.0, min(1.0, volume)) : 0
            if volume != clamped { volume = clamped; return }
            guard !isBatchUpdatingLevels else { return }
            if clamped < 1.0 && softwareBoostDB > 0 {
                isBatchUpdatingLevels = true
                softwareBoostDB = 0
                isBatchUpdatingLevels = false
            }
            scheduleVolumePersistence()
            applyEffectivePlayerVolume()
            emitMasterLevels()
        }
    }
    public var softwareBoostDB: Float = 0.0 {
        didSet {
            let clamped: Float = softwareBoostDB.isFinite ? max(0.0, min(6.0, softwareBoostDB)) : 0
            if softwareBoostDB != clamped { softwareBoostDB = clamped; return }
            guard !isBatchUpdatingLevels else { return }
            scheduleVolumePersistence()
            applyEffectivePlayerVolume()
            emitMasterLevels()
        }
    }
    @Published public var isMuted: Bool = false {
        didSet {
            UserDefaults.standard.set(isMuted, forKey: PersistenceKeys.isMuted)
            applyEffectivePlayerVolume()
            emitMasterLevels()
        }
    }

    private var isBatchUpdatingLevels = false
    private var volumePersistTask: Task<Void, Never>?

    private func emitMasterLevels() {
        let levels = MasterAudioLevels(
            volume: volume,
            softwareBoostDB: softwareBoostDB,
            balance: balance,
            isMuted: isMuted
        )
        if masterLevelsPublisher.value != levels {
            masterLevelsPublisher.send(levels)
        }
    }

    private func scheduleVolumePersistence() {
        volumePersistTask?.cancel()
        let v = volume
        let b = softwareBoostDB
        volumePersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, self != nil else { return }
            UserDefaults.standard.set(v, forKey: PersistenceKeys.volume)
            UserDefaults.standard.set(b, forKey: PersistenceKeys.softwareBoostDB)
        }
    }

    public func setCombinedMasterLevel(volume newVolume: Float, softwareBoostDB newBoost: Float, unmuteIfMuted: Bool = true) {
        let clampedVol = newVolume.isFinite ? max(0.0, min(1.0, newVolume)) : 0.0
        let clampedBoost = clampedVol < 1.0 - 0.0001
            ? 0.0
            : (newBoost.isFinite ? max(0.0, min(6.0, newBoost)) : 0.0)
        isBatchUpdatingLevels = true
        volume = clampedVol
        softwareBoostDB = clampedBoost
        isBatchUpdatingLevels = false
        if unmuteIfMuted && isMuted {
            isMuted = false
        } else {
            applyEffectivePlayerVolume()
            emitMasterLevels()
        }
        scheduleVolumePersistence()
    }

    private enum PersistenceKeys {
        static let volume = "iDigiPlayer.playback.volume"
        static let softwareBoostDB = "iDigiPlayer.playback.softwareBoostDB"
        static let isMuted = "iDigiPlayer.playback.isMuted"
    }

    private func applyEffectivePlayerVolume() {
        guard !isMuted else {
            playerNode.volume = 0.0
            return
        }
        let base = max(0.0, min(1.0, volume))
        let boostMultiplier: Float = softwareBoostDB > 0 ? pow(10.0, softwareBoostDB / 20.0) : 1.0
        playerNode.volume = base * boostMultiplier
    }
    @Published public private(set) var errorMessage: String?
    public var onPlaybackStarted: (() -> Void)?

    // MARK: - Published Multi-Tier Engine & Telemetry State (@MainActor)

    @Published public var engineMode: OpticalEngineMode {
        didSet {
            guard oldValue != engineMode else { return }
            UserDefaults.standard.set(engineMode.rawValue, forKey: OpticalEngineDefaults.engineModeKey)
            handleEngineModeChanged(from: oldValue, to: engineMode)
        }
    }

    @Published public private(set) var ramCacheProgress: Double = 0.0
    @Published public private(set) var cachedTrackIDs: Set<Int> = []
    @Published public private(set) var reportedHardwareSpeedKBps: UInt16 = 0
    public var reportedHardwareSpeedX: Double { Double(reportedHardwareSpeedKBps) / 176.4 }
    @Published public private(set) var currentBytesPerSecond: Double = 0.0
    public var currentReadSpeedMultiplier: Double { currentBytesPerSecond / CDRAMCacheManager.redBook1xBytesPerSecond }
    public var currentMBPerSecond: Double { currentBytesPerSecond / 1_000_000 }
    @Published public private(set) var totalDiscMBReadThisSession: Double = 0
    @Published public private(set) var averageSessionSpeedX: Double = 0
    @Published public private(set) var ramBytesAllocated: Int64 = 0
    @Published public private(set) var isDriveSpunDown: Bool = true
    @Published public private(set) var hardwareSpeedControlStatus: String = OpticalHardwareSpeedResult.idle.statusDescription
    @Published public private(set) var needsHardwareAuthorization: Bool = !OpticalHardwareControl.isHelperInstalled()
    @Published public private(set) var isHardwareControlAuthorized: Bool = OpticalHardwareControl.isHelperInstalled()

    // MARK: - Private Audio & Streaming Properties

    private var audioEngine = AVAudioEngine()
    private var playerNode = AVAudioPlayerNode()
    private var isEngineConfigured: Bool = false
    private var configuredFormat: AVAudioFormat?
    private let standardFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100.0, channels: 2)!

    // Used only in .standard mode (live stream)
    private let ioQueue = DispatchQueue(label: "com.iDigiPlayer.opticalStreamQueue", qos: .userInitiated)
    private var activeDirectDecoder: CDPCMStreamDecoder?
    private var standardRawDeviceFD: Int32 = -1
    private var standardReadSamples: [(timestamp: CFAbsoluteTime, bytes: Int64)] = []
    private var standardStreamStartTime: CFAbsoluteTime = 0.0

    // Used in .hiFi and .ultraHiFi modes (single-laser RAM cache)
    private var outputDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var ramCacheManager: CDRAMCacheManager!
    private var initialRAMReadTask: Task<Void, Never>?
    private var ramReadTask: Task<Void, Never>?

    private var activeSessionID: UInt64 = 0
    private var nextFrameToSchedule: Int64 = 0
    private var buffersInFlight: Int = 0
    private var reachedEndOfTrack: Bool = false
    private var baseTimeOffset: TimeInterval = 0.0

    private let initialChunkFrames: AVAudioFrameCount = 14_700
    private let steadyChunkFrames: AVAudioFrameCount = 44_100
    private let maxBuffersInFlight: Int = 8

    private var progressTimer: Timer?
    private var lastPeaksSyncTime: TimeInterval = 0
    private var lastPeaksSyncWasComplete = false
    private var peakLoadTask: Task<Void, Never>?
    private var tracks: [AudioCDTrack] = []
    private var cachedHelperInstalled: Bool = OpticalHardwareControl.isHelperInstalled()
    private var lastSyncedPeaksRevision: UInt64 = 0
    private var lastSyncedPeaksTrackIndex: Int = -1

    struct InFlightScopeSegment {
        let startFrame: Int64
        let frameCount: Int
        let sampleRate: Double
        let monoSamples: [Float]
    }
    private var inFlightScopeSegments: [InFlightScopeSegment] = []

    @Published public var keepCDInRAMDuringDigital: Bool {
        didSet {
            UserDefaults.standard.set(keepCDInRAMDuringDigital, forKey: OpticalEngineDefaults.keepCDInRAMDuringDigitalKey)
        }
    }

    public init() {
        let defaults = UserDefaults.standard
        self.keepCDInRAMDuringDigital = defaults.object(forKey: OpticalEngineDefaults.keepCDInRAMDuringDigitalKey) as? Bool ?? true
        let savedModeRaw = defaults.string(forKey: OpticalEngineDefaults.engineModeKey) ?? ""
        self.engineMode = OpticalEngineMode(rawValue: savedModeRaw) ?? .hiFi

        if defaults.object(forKey: PersistenceKeys.volume) != nil {
            let savedVolume = defaults.float(forKey: PersistenceKeys.volume)
            self.volume = savedVolume.isFinite ? max(0.0, min(1.0, savedVolume)) : 1.0
        }
        if defaults.object(forKey: PersistenceKeys.softwareBoostDB) != nil && self.volume >= 1.0 - 0.0001 {
            let savedBoost = defaults.float(forKey: PersistenceKeys.softwareBoostDB)
            self.softwareBoostDB = savedBoost.isFinite ? max(0.0, min(6.0, savedBoost)) : 0.0
        }
        if defaults.object(forKey: PersistenceKeys.isMuted) != nil {
            self.isMuted = defaults.bool(forKey: PersistenceKeys.isMuted)
        }
        applyEffectivePlayerVolume()
        emitMasterLevels()

        audioEngine.attach(playerNode)

        self.ramCacheManager = CDRAMCacheManager { [weak self] telemetry in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.applyTelemetrySnapshot(telemetry)
            }
        }

        registerOutputDeviceListener()
        refreshOutputDeviceName()
    }

    private func applyTelemetrySnapshot(_ telemetry: CDRAMCacheTelemetry) {
        if abs(ramCacheProgress - telemetry.ramCacheProgress) >= 0.001 || telemetry.isCachingComplete || telemetry.ramCacheProgress == 0 {
            if ramCacheProgress != telemetry.ramCacheProgress {
                ramCacheProgress = telemetry.ramCacheProgress
            }
        }
        if cachedTrackIDs != telemetry.cachedTrackIDs {
            cachedTrackIDs = telemetry.cachedTrackIDs
        }
        if reportedHardwareSpeedKBps != telemetry.reportedHardwareSpeedKBps {
            reportedHardwareSpeedKBps = telemetry.reportedHardwareSpeedKBps
        }
        if abs(currentBytesPerSecond - telemetry.currentBytesPerSecond) >= 500 || telemetry.currentBytesPerSecond == 0 {
            if currentBytesPerSecond != telemetry.currentBytesPerSecond {
                currentBytesPerSecond = telemetry.currentBytesPerSecond
            }
        }
        if abs(totalDiscMBReadThisSession - telemetry.totalDiscMBReadThisSession) >= 0.01 || telemetry.totalDiscMBReadThisSession == 0 || telemetry.isCachingComplete {
            if totalDiscMBReadThisSession != telemetry.totalDiscMBReadThisSession {
                totalDiscMBReadThisSession = telemetry.totalDiscMBReadThisSession
            }
        }
        if abs(averageSessionSpeedX - telemetry.averageSessionSpeedX) >= 0.05 || telemetry.averageSessionSpeedX == 0 || telemetry.isCachingComplete {
            if averageSessionSpeedX != telemetry.averageSessionSpeedX {
                averageSessionSpeedX = telemetry.averageSessionSpeedX
            }
        }
        if ramBytesAllocated != telemetry.ramBytesAllocated,
           abs(ramBytesAllocated - telemetry.ramBytesAllocated) >= 256 * 1024 || telemetry.ramBytesAllocated == 0 || telemetry.isCachingComplete {
            ramBytesAllocated = telemetry.ramBytesAllocated
        }
        if isDriveSpunDown != telemetry.isDriveSpunDown {
            isDriveSpunDown = telemetry.isDriveSpunDown
        }
        if hardwareSpeedControlStatus != telemetry.hardwareSpeedControlStatus {
            hardwareSpeedControlStatus = telemetry.hardwareSpeedControlStatus
        }
        if needsHardwareAuthorization != telemetry.needsHardwareAuthorization {
            needsHardwareAuthorization = telemetry.needsHardwareAuthorization
        }
        let authorized = cachedHelperInstalled && !telemetry.needsHardwareAuthorization
        if isHardwareControlAuthorized != authorized {
            isHardwareControlAuthorized = authorized
        }
        if engineMode != .standard, currentTrackIndex < tracks.count {
            let now = ProcessInfo.processInfo.systemUptime
            let complete = telemetry.cachedTrackIDs.contains(tracks[currentTrackIndex].trackNumber)
            guard now - lastPeaksSyncTime >= 0.5 || (complete && !lastPeaksSyncWasComplete) else { return }
            lastPeaksSyncTime = now
            lastPeaksSyncWasComplete = complete
            let revToCheck = (lastSyncedPeaksTrackIndex == currentTrackIndex) ? lastSyncedPeaksRevision : 0
            if let updated = ramCacheManager.peaksIfUpdated(forTrackIndex: currentTrackIndex, afterRevision: revToCheck) {
                lastSyncedPeaksTrackIndex = currentTrackIndex
                lastSyncedPeaksRevision = updated.revision
                if currentTrackPeaks != updated.peaks {
                    currentTrackPeaks = updated.peaks
                }
            }
        }
    }

    /// Runs the one-time macOS administrator setup to permanently authorize direct `/dev/rdiskX` hardware control
    /// (`DKIOCCDSETSPEED` and raw `DKIOCCDREAD` sector extraction) without future password prompts.
    public func authorizeDirectDriveHardwareControl() {
        let activeURL = currentTrack?.fileURL ?? tracks.first?.fileURL
        let result = OpticalHardwareControl.authorizeDirectHardwareControl(
            activeTrackURL: activeURL,
            mode: engineMode
        )
        self.cachedHelperInstalled = OpticalHardwareControl.isHelperInstalled()
        self.isHardwareControlAuthorized = self.cachedHelperInstalled
        self.needsHardwareAuthorization = !self.isHardwareControlAuthorized
        self.hardwareSpeedControlStatus = result.message

        if result.success {
            if engineMode == .hiFi || engineMode == .ultraHiFi {
                ramCacheManager.refreshHardwareSpeedControl()
            } else if let url = activeURL {
                let speedRes = OpticalHardwareControl.openRawDeviceAndApplySpeed(
                    forFileURL: url,
                    mode: .standard,
                    existingRawFD: standardRawDeviceFD
                )
                standardRawDeviceFD = speedRes.rawDeviceFD
                hardwareSpeedControlStatus = speedRes.statusDescription
                needsHardwareAuthorization = speedRes.needsAuthorization
            }
        }
    }

    // MARK: - Track Management

    /// Sets the list of tracks available for playback.
    public func setTracks(_ newTracks: [AudioCDTrack], autoSelectFirst: Bool = true) {
        let isSameDisc = !newTracks.isEmpty
            && newTracks.count == tracks.count
            && zip(newTracks, tracks).allSatisfy { $0.fileURL == $1.fileURL && $0.trackNumber == $1.trackNumber }

        self.tracks = newTracks

        if newTracks.isEmpty {
            stop()
            ramCacheManager.purge()
            resetTelemetryToIdle()
            self.currentTrack = nil
            self.currentTrackIndex = 0
            self.currentTrackPeaks = []
            self.peakLoadTask?.cancel()
            self.currentTime = 0.0
            self.duration = 0.0
            return
        }


        if !isSameDisc {
            ramCacheManager.purge()
            resetTelemetryToIdle()
        }

        if engineMode == .hiFi || engineMode == .ultraHiFi {
            if !isSameDisc || !ramCacheManager.isConfigured(for: newTracks, mode: engineMode) {
                ramCacheManager.configureSession(
                    tracks: newTracks,
                    mode: engineMode,
                    initialTrackIndex: isSameDisc ? currentTrackIndex : 0,
                    initialFrameOffset: isSameDisc ? Int64(currentTime * 44_100.0) : 0
                )
            }
        } else {
            ramCacheManager.pauseIngestionKeepingCache()
        }

        if autoSelectFirst {
            if let current = currentTrack,
               let matchingIndex = newTracks.firstIndex(where: { $0.fileURL == current.fileURL && $0.trackNumber == current.trackNumber }) {
                self.currentTrackIndex = matchingIndex
                self.currentTrack = newTracks[matchingIndex]
                self.duration = newTracks[matchingIndex].duration
                refreshTrackPeaks()
            } else {
                selectTrack(at: 0, autoPlay: false)
            }
        }
    }

    /// Selects a track by index.
    /// When `autoPlay` is false, updates UI state in 0 ms and reprioritizes the RAM ingester if active.
    public func selectTrack(at index: Int, autoPlay: Bool = false) {
        guard index >= 0 && index < tracks.count else { return }

        let wasPlaying = (playbackState == .playing)
        let shouldPlay = autoPlay || wasPlaying

        tearDownActiveStream()

        self.currentTrackIndex = index
        let track = tracks[index]
        self.currentTrack = track
        self.duration = track.duration
        self.currentTime = 0.0
        self.baseTimeOffset = 0.0
        self.errorMessage = nil
        refreshTrackPeaks()

        if engineMode == .hiFi || engineMode == .ultraHiFi {
            ramCacheManager.reprioritize(toTrackIndex: index, startFrame: 0)
        }

        if shouldPlay {
            startStreaming(track: track, trackIndex: index, fromTime: 0.0)
        } else {
            self.playbackState = .stopped
            self.isBuffering = false
            stopProgressTimer()
        }
    }

    // MARK: - Transport Controls

    public func togglePlayPause() {
        switch playbackState {
        case .playing:
            pause()
        case .paused, .stopped:
            play()
        }
    }

    public func play() {
        // PLAY while already playing is a no-op; never tear down the active stream.
        if playbackState == .playing { return }

        guard !tracks.isEmpty else {
            errorMessage = "No tracks available to play."
            return
        }

        // Resume from pause if buffers are already scheduled on the node
        if playbackState == .paused, buffersInFlight > 0 {
            do {
                onPlaybackStarted?()
                if !audioEngine.isRunning {
                    try audioEngine.start()
                }
                playerNode.play()
                playbackState = .playing
                if engineMode == .standard {
                    isDriveSpunDown = false
                }
                errorMessage = nil
                startProgressTimer()
                return
            } catch {
                // Fall through to full stream restart
            }
        }

        if currentTrack == nil {
            currentTrackIndex = 0
            currentTrack = tracks[0]
            duration = tracks[0].duration
        }

        guard let track = currentTrack else { return }
        startStreaming(track: track, trackIndex: currentTrackIndex, fromTime: currentTime)
    }

    public func pause() {
        guard playbackState == .playing else { return }
        if isBuffering {
            tearDownActiveStream()
            playbackState = .paused
            isBuffering = false
            return
        }
        updateProgressFromNode()
        playerNode.pause()
        playbackState = .paused
        isBuffering = false
        if engineMode == .standard {
            currentBytesPerSecond = 0.0
        }
        stopProgressTimer()
    }

    /// Stops playback. In `.standard` mode, closes open file descriptors immediately.
    /// In `.hiFi` / `.ultraHiFi` modes, stops audio output while keeping cached RAM intact unless ejected.
    public func stop() {
        tearDownActiveStream()
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        currentTime = 0.0
        baseTimeOffset = 0.0
        playbackState = .stopped
        isBuffering = false
        if engineMode == .standard {
            isDriveSpunDown = true
            currentBytesPerSecond = 0.0
        }
        stopProgressTimer()
    }

    /// Pause optical ingestion during digital playback, retaining RAM by default and the resume position.
    public func releasePinnedRAMCacheIfIdle() {
        guard playbackState != .playing else { return }
        tearDownActiveStream()
        if keepCDInRAMDuringDigital {
            ramCacheManager.pauseIngestionKeepingCache()
        } else {
            ramCacheManager.purge()
            resetTelemetryToIdle()
        }
    }

    /// Purges all RAM caches and closes all open file handles (called prior to disc eject).
    public func purgeCacheForEject() {
        stop()
        ramCacheManager.purge()
        currentTrackPeaks = []
        peakLoadTask?.cancel()
        WaveformPeakAnalyzer.shared.clearCache()
        resetTelemetryToIdle()
    }

    public func nextTrack() {
        guard !tracks.isEmpty else { return }
        let nextIndex = currentTrackIndex + 1

        if nextIndex < tracks.count {
            selectTrack(at: nextIndex, autoPlay: playbackState == .playing)
        } else {
            stop()
        }
    }

    public func previousTrack() {
        guard !tracks.isEmpty else { return }

        if currentTime > 3.0 {
            seek(to: 0.0)
            return
        }

        let prevIndex = currentTrackIndex - 1
        if prevIndex >= 0 {
            selectTrack(at: prevIndex, autoPlay: playbackState == .playing)
        } else {
            seek(to: 0.0)
        }
    }

    public func seekToStart() {
        seek(to: 0.0)
    }

    public func scrub(by deltaSeconds: TimeInterval) {
        guard let track = currentTrack else { return }
        let trackDuration = duration > 0 ? duration : track.duration
        let referenceTime = playbackState == .playing ? livePlaybackTime() : currentTime
        let target = max(0.0, min(trackDuration, referenceTime + deltaSeconds))
        seek(to: target)
    }

    public func adjustVolume(by delta: Float) {
        guard delta != 0 else { return }
        if delta > 0 {
            if isMuted {
                isMuted = false
            }
            if volume < 1.0 - 0.0001 {
                volume = min(1.0, volume + delta)
            } else {
                volume = 1.0
                let boostStep: Float = delta >= 0.09 ? 1.0 : 0.5
                softwareBoostDB = min(6.0, ((softwareBoostDB + boostStep) * 2.0).rounded() / 2.0)
            }
        } else {
            if softwareBoostDB > 0.01 {
                let boostStep: Float = abs(delta) >= 0.09 ? 1.0 : 0.5
                softwareBoostDB = max(0.0, ((softwareBoostDB - boostStep) * 2.0).rounded() / 2.0)
            } else {
                softwareBoostDB = 0.0
                volume = max(0.0, volume + delta)
            }
        }
    }

    public func toggleMute() {
        isMuted.toggle()
    }

    public func seek(to targetSeconds: TimeInterval) {
        guard let track = currentTrack else { return }
        let clamped = max(0.0, min(duration > 0 ? duration : track.duration, targetSeconds))

        if engineMode == .hiFi || engineMode == .ultraHiFi {
            ramCacheManager.reprioritize(
                toTrackIndex: currentTrackIndex,
                startFrame: Int64(clamped * 44_100.0)
            )
        }

        if playbackState == .playing {
            startStreaming(track: track, trackIndex: currentTrackIndex, fromTime: clamped)
        } else {
            tearDownActiveStream()
            currentTime = clamped
            baseTimeOffset = clamped
        }
    }

    // MARK: - Mode Switching

    private func handleEngineModeChanged(from oldMode: OpticalEngineMode, to newMode: OpticalEngineMode) {
        guard !tracks.isEmpty else {
            resetTelemetryToIdle()
            return
        }

        if oldMode != .standard && newMode != .standard {
            ramCacheManager.configureSession(tracks: tracks, mode: newMode,
                initialTrackIndex: currentTrackIndex, initialFrameOffset: Int64(currentTime * 44_100))
            return
        }
        let wasPlaying = (playbackState == .playing)
        let savedTime = currentTime
        tearDownActiveStream()

        if newMode == .standard {
            // Pin all cached audio in Unified Memory while stopping background ingestion and closing its FDs
            ramCacheManager.pauseIngestionKeepingCache()
            reportedHardwareSpeedKBps = 0
            currentBytesPerSecond = 0.0
            isDriveSpunDown = true
        } else {
            // Close any direct .standard decoder first so Single-Laser Ownership is preserved
            if let oldDirect = activeDirectDecoder {
                activeDirectDecoder = nil
                ioQueue.async { oldDirect.close() }
            }
            ramCacheManager.configureSession(
                tracks: tracks,
                mode: newMode,
                initialTrackIndex: currentTrackIndex,
                initialFrameOffset: Int64(savedTime * 44_100.0)
            )
        }

        refreshTrackPeaks()

        if wasPlaying, let track = currentTrack {
            startStreaming(track: track, trackIndex: currentTrackIndex, fromTime: savedTime)
        }
    }

    private func resetTelemetryToIdle() {
        reportedHardwareSpeedKBps = 0
        ramCacheProgress = 0.0
        cachedTrackIDs = []
        currentBytesPerSecond = 0.0
        ramBytesAllocated = 0
        isDriveSpunDown = true
        cachedHelperInstalled = OpticalHardwareControl.isHelperInstalled()
        isHardwareControlAuthorized = cachedHelperInstalled
        needsHardwareAuthorization = !isHardwareControlAuthorized
        hardwareSpeedControlStatus = OpticalHardwareSpeedResult.idle.statusDescription
    }

    // MARK: - Unified Streaming Dispatch (.standard vs .hiFi / .ultraHiFi)

    private func tearDownActiveStream() {
        activeSessionID &+= 1
        initialRAMReadTask?.cancel()
        initialRAMReadTask = nil
        ramReadTask?.cancel()
        ramReadTask = nil

        if isEngineConfigured {
            playerNode.stop()
        }
        let oldDecoder = activeDirectDecoder
        activeDirectDecoder = nil
        let oldRawFD = standardRawDeviceFD
        standardRawDeviceFD = -1
        standardReadSamples.removeAll()
        inFlightScopeSegments.removeAll()
        buffersInFlight = 0
        reachedEndOfTrack = false
        nextFrameToSchedule = 0

        if oldDecoder != nil || oldRawFD >= 0 {
            ioQueue.async {
                oldDecoder?.close()
                if oldRawFD >= 0 {
                    Darwin.close(oldRawFD)
                }
            }
        }
    }

    private func startStreaming(track: AudioCDTrack, trackIndex: Int, fromTime startTime: TimeInterval) {
        tearDownActiveStream()
        onPlaybackStarted?()

        let sessionID = activeSessionID
        let clampedStart = max(0.0, startTime)

        self.playbackState = .playing
        self.isBuffering = true
        self.currentTime = clampedStart
        self.baseTimeOffset = clampedStart
        self.errorMessage = nil

        switch engineMode {
        case .standard:
            startStandardLiveStream(track: track, fromTime: clampedStart, sessionID: sessionID)
        case .hiFi:
            startRAMCachedStream(track: track, trackIndex: trackIndex, fromTime: clampedStart, sessionID: sessionID)
        case .ultraHiFi:
            startRAMCachedStream(track: track, trackIndex: trackIndex, fromTime: clampedStart, sessionID: sessionID)
        }
    }

    // MARK: - Tier 2 & 3: Single-Laser RAM-Cached Playback (.hiFi & .ultraHiFi)

    private func startRAMCachedStream(
        track: AudioCDTrack,
        trackIndex: Int,
        fromTime startTime: TimeInterval,
        sessionID: UInt64
    ) {
        let startFrame = Int64(startTime * 44_100.0)
        if !ramCacheManager.isConfigured(for: tracks, mode: engineMode) {
            ramCacheManager.configureSession(tracks: tracks, mode: engineMode,
                initialTrackIndex: trackIndex, initialFrameOffset: startFrame)
        }
        ramCacheManager.reprioritize(toTrackIndex: trackIndex, startFrame: startFrame)

        initialRAMReadTask = Task { @MainActor [weak self] in
            guard let self = self, self.activeSessionID == sessionID else { return }

            // Fetch the first chunk strictly from the single-laser RAM cache
            guard let firstBuffer = await self.ramCacheManager.readBufferFromRAM(
                trackIndex: trackIndex,
                startFrame: startFrame,
                frameCount: Int(self.initialChunkFrames),
                outputFormat: self.standardFormat
            ) else {
                guard !Task.isCancelled, self.activeSessionID == sessionID else { return }
                self.isBuffering = false
                self.playbackState = .stopped
                self.errorMessage = self.ramCacheManager.failureMessage ?? "Unable to read the requested CD audio."
                return
            }

            guard !Task.isCancelled, self.activeSessionID == sessionID else { return }

            let rateMatch = await CoreAudioSampleRateController.matchDefaultOutputDeviceAsync(to: self.standardFormat.sampleRate)
            guard !Task.isCancelled, self.activeSessionID == sessionID else { return }

            do {
                try self.configureEngineIfNeeded(format: self.standardFormat, forceRebuildGraph: rateMatch.didChangeHardwareRate)
                if let info = self.ramCacheManager.trackFormatInfo(trackIndex: trackIndex), info.sampleRate > 0 {
                    let knownDuration = Double(info.totalFrames) / info.sampleRate
                    if knownDuration > 0 {
                        self.duration = knownDuration
                    }
                }

                self.nextFrameToSchedule = startFrame + Int64(firstBuffer.frameLength)
                self.reachedEndOfTrack = false
                self.scheduleRAMBufferOnNode(firstBuffer, startFrame: startFrame, trackIndex: trackIndex, sessionID: sessionID)
                self.playerNode.play()
                self.isBuffering = false
                self.startProgressTimer()
                self.refillRAMReadAheadBuffers(trackIndex: trackIndex, sessionID: sessionID)
            } catch {
                self.isBuffering = false
                self.playbackState = .stopped
                self.errorMessage = "Audio output error: \(error.localizedDescription)"
            }
        }
    }

    private func refillRAMReadAheadBuffers(trackIndex: Int, sessionID: UInt64) {
        guard
            activeSessionID == sessionID,
            !reachedEndOfTrack,
            buffersInFlight < maxBuffersInFlight,
            ramReadTask == nil
        else {
            return
        }

        let startFrame = nextFrameToSchedule
        let framesToRead = CDRAMCacheManager.chunkFrames // 1 chunk = 14,700 frames = 0.333s

        ramReadTask = Task { @MainActor [weak self] in
            guard let self = self, self.activeSessionID == sessionID else { return }
            let nextBuffer = await self.ramCacheManager.readBufferFromRAM(
                trackIndex: trackIndex,
                startFrame: startFrame,
                frameCount: framesToRead,
                outputFormat: self.standardFormat
            )
            guard !Task.isCancelled, self.activeSessionID == sessionID else { return }
            self.ramReadTask = nil

            if let nextBuffer = nextBuffer, nextBuffer.frameLength > 0 {
                self.nextFrameToSchedule = startFrame + Int64(nextBuffer.frameLength)
                if let info = self.ramCacheManager.trackFormatInfo(trackIndex: trackIndex),
                   self.nextFrameToSchedule >= info.totalFrames {
                    self.reachedEndOfTrack = true
                }
                self.scheduleRAMBufferOnNode(nextBuffer, startFrame: startFrame, trackIndex: trackIndex, sessionID: sessionID)
                if !self.reachedEndOfTrack && self.buffersInFlight < self.maxBuffersInFlight {
                    self.refillRAMReadAheadBuffers(trackIndex: trackIndex, sessionID: sessionID)
                }
            } else {
                if let failure = self.ramCacheManager.failureMessage {
                    self.stop()
                    self.errorMessage = failure
                    return
                }
                self.reachedEndOfTrack = true
                if self.buffersInFlight == 0 && self.playbackState == .playing {
                    self.nextTrack()
                }
            }
        }
    }

    private func recordScopeSegment(from buffer: AVAudioPCMBuffer, startFrame: Int64) {
        let count = Int(buffer.frameLength)
        guard count > 0, let channelData = buffer.floatChannelData else { return }
        let chCount = Int(buffer.format.channelCount)
        let left = channelData[0]
        let right = chCount > 1 ? channelData[1] : channelData[0]
        var mono = [Float](repeating: 0.0, count: count)
        for i in 0..<count {
            mono[i] = 0.5 * (left[i] + right[i])
        }
        inFlightScopeSegments.append(
            InFlightScopeSegment(
                startFrame: startFrame,
                frameCount: count,
                sampleRate: buffer.format.sampleRate,
                monoSamples: mono
            )
        )
        if inFlightScopeSegments.count > maxBuffersInFlight + 2 {
            inFlightScopeSegments.removeFirst(inFlightScopeSegments.count - (maxBuffersInFlight + 2))
        }
    }

    private func scheduleRAMBufferOnNode(_ buffer: AVAudioPCMBuffer, startFrame: Int64, trackIndex: Int, sessionID: UInt64) {
        recordScopeSegment(from: buffer, startFrame: startFrame)
        buffersInFlight += 1
        playerNode.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.activeSessionID == sessionID else { return }
                self.buffersInFlight = max(0, self.buffersInFlight - 1)
                if self.reachedEndOfTrack {
                    if self.buffersInFlight == 0 && self.playbackState == .playing {
                        self.nextTrack()
                    }
                } else {
                    self.refillRAMReadAheadBuffers(trackIndex: trackIndex, sessionID: sessionID)
                }
            }
        }
    }

    // MARK: - Tier 1: Standard Live Disc Stream (.standard)

    private func recordStandardReadBytes(_ bytes: Int64) {
        guard engineMode == .standard else { return }
        let now = CFAbsoluteTimeGetCurrent()
        if bytes > 0 {
            standardReadSamples.append((timestamp: now, bytes: bytes))
        }
        let cutoff = now - 1.0
        while let first = standardReadSamples.first, first.timestamp < cutoff {
            standardReadSamples.removeFirst()
        }
        let totalBytes = standardReadSamples.reduce(Int64(0)) { $0 + $1.bytes }
        let windowSec = min(1.0, max(0.15, now - standardStreamStartTime))
        currentBytesPerSecond = Double(totalBytes) / windowSec
    }

    private func startStandardLiveStream(
        track: AudioCDTrack,
        fromTime clampedStart: TimeInterval,
        sessionID: UInt64
    ) {
        let trackURL = track.fileURL
        isDriveSpunDown = false
        standardReadSamples.removeAll()
        standardStreamStartTime = CFAbsoluteTimeGetCurrent()
        currentBytesPerSecond = 0.0

        ioQueue.async { [weak self] in
            let hwResult = OpticalHardwareControl.openRawDeviceAndApplySpeed(
                forFileURL: trackURL,
                mode: .standard
            )
            do {
                let decoder = try CDPCMStreamDecoder(url: trackURL)
                let rateMatch = CoreAudioSampleRateController.matchDefaultOutputDevice(to: decoder.outputFormat.sampleRate)
                let startFrame = Int64(clampedStart * decoder.sampleRate)
                let firstBuffer = try decoder.readBuffer(
                    startFrame: startFrame,
                    frameCount: 14_700
                )

                Task { @MainActor [weak self] in
                    guard let self = self, self.activeSessionID == sessionID else {
                        decoder.close()
                        if hwResult.rawDeviceFD >= 0 {
                            Darwin.close(hwResult.rawDeviceFD)
                        }
                        return
                    }

                    self.standardRawDeviceFD = hwResult.rawDeviceFD
                    self.reportedHardwareSpeedKBps = hwResult.reportedSpeedKBps
                    self.hardwareSpeedControlStatus = hwResult.statusDescription
                    self.needsHardwareAuthorization = hwResult.needsAuthorization
                    self.isHardwareControlAuthorized = OpticalHardwareControl.isHelperInstalled() && !hwResult.needsAuthorization

                    do {
                        try self.configureEngineIfNeeded(format: decoder.outputFormat, forceRebuildGraph: rateMatch.didChangeHardwareRate)
                        self.activeDirectDecoder = decoder
                        if decoder.duration > 0 {
                            self.duration = decoder.duration
                        }

                        if let firstBuffer = firstBuffer {
                            self.recordStandardReadBytes(Int64(firstBuffer.frameLength) * 4)
                            self.nextFrameToSchedule = startFrame + Int64(firstBuffer.frameLength)
                            self.reachedEndOfTrack = (self.nextFrameToSchedule >= decoder.totalFrames)
                            self.scheduleDirectBufferOnNode(firstBuffer, startFrame: startFrame, sessionID: sessionID)
                            self.playerNode.play()
                            self.isBuffering = false
                            self.startProgressTimer()
                            self.refillDirectReadAheadBuffers(sessionID: sessionID)
                        } else {
                            self.isBuffering = false
                            self.nextTrack()
                        }
                    } catch {
                        decoder.close()
                        if self.standardRawDeviceFD >= 0 {
                            Darwin.close(self.standardRawDeviceFD)
                            self.standardRawDeviceFD = -1
                        }
                        self.isBuffering = false
                        self.playbackState = .stopped
                        self.errorMessage = "Audio output error: \(error.localizedDescription)"
                    }
                }
            } catch {
                if hwResult.rawDeviceFD >= 0 {
                    Darwin.close(hwResult.rawDeviceFD)
                }
                Task { @MainActor [weak self] in
                    guard let self = self, self.activeSessionID == sessionID else { return }
                    self.isBuffering = false
                    self.playbackState = .stopped
                    self.errorMessage = "Unable to read \(track.title): \(error.localizedDescription)"
                    self.stopProgressTimer()
                }
            }
        }
    }

    private func refillDirectReadAheadBuffers(sessionID: UInt64) {
        guard
            activeSessionID == sessionID,
            !reachedEndOfTrack,
            buffersInFlight < maxBuffersInFlight,
            let decoder = activeDirectDecoder
        else {
            return
        }

        let startFrame = nextFrameToSchedule
        let chunkFrames = steadyChunkFrames
        nextFrameToSchedule += Int64(chunkFrames)
        if nextFrameToSchedule >= decoder.totalFrames {
            reachedEndOfTrack = true
        }

        ioQueue.async { [weak self] in
            let nextBuffer = try? decoder.readBuffer(startFrame: startFrame, frameCount: chunkFrames)

            Task { @MainActor [weak self] in
                guard let self = self, self.activeSessionID == sessionID else { return }
                if let nextBuffer = nextBuffer {
                    self.recordStandardReadBytes(Int64(nextBuffer.frameLength) * 4)
                    self.scheduleDirectBufferOnNode(nextBuffer, startFrame: startFrame, sessionID: sessionID)
                    if !self.reachedEndOfTrack && self.buffersInFlight < self.maxBuffersInFlight {
                        self.refillDirectReadAheadBuffers(sessionID: sessionID)
                    }
                } else {
                    self.reachedEndOfTrack = true
                    if self.buffersInFlight == 0 && self.playbackState == .playing {
                        self.nextTrack()
                    }
                }
            }
        }
    }

    private func scheduleDirectBufferOnNode(_ buffer: AVAudioPCMBuffer, startFrame: Int64, sessionID: UInt64) {
        recordScopeSegment(from: buffer, startFrame: startFrame)
        buffersInFlight += 1
        playerNode.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.activeSessionID == sessionID else { return }
                self.buffersInFlight = max(0, self.buffersInFlight - 1)
                if self.reachedEndOfTrack {
                    if self.buffersInFlight == 0 && self.playbackState == .playing {
                        self.nextTrack()
                    }
                } else {
                    self.refillDirectReadAheadBuffers(sessionID: sessionID)
                }
            }
        }
    }

    // MARK: - CoreAudio Engine Configuration

    private func configureEngineIfNeeded(format: AVAudioFormat, forceRebuildGraph: Bool = false) throws {
        let outputRateMismatch = isEngineConfigured
            && abs(audioEngine.outputNode.outputFormat(forBus: 0).sampleRate - format.sampleRate) > 1.0
            && (CoreAudioSampleRateController.defaultOutputDeviceID()
                .flatMap { CoreAudioSampleRateController.currentNominalSampleRate(of: $0) }
                .map { abs($0 - format.sampleRate) <= 1.0 } ?? false)

        if forceRebuildGraph || outputRateMismatch {
            if audioEngine.isRunning {
                audioEngine.stop()
            }
            audioEngine = AVAudioEngine()
            playerNode = AVAudioPlayerNode()
            audioEngine.attach(playerNode)
            isEngineConfigured = false
            configuredFormat = nil
        }

        let formatChanged = configuredFormat.map {
            $0.sampleRate != format.sampleRate || $0.channelCount != format.channelCount
                || $0.commonFormat != format.commonFormat || $0.isInterleaved != format.isInterleaved
        } ?? true
        if !isEngineConfigured || formatChanged {
            if audioEngine.isRunning {
                audioEngine.stop()
            }
            audioEngine.disconnectNodeOutput(playerNode)
            audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: format)
            audioEngine.connect(audioEngine.mainMixerNode, to: audioEngine.outputNode, format: nil)
            configuredFormat = format
            isEngineConfigured = true
        }
        applyEffectivePlayerVolume()
        playerNode.pan = max(-1, min(1, balance))
        if !audioEngine.isRunning {
            audioEngine.prepare()
            do {
                try audioEngine.start()
            } catch {
                // An output route can disappear while the engine is stopped.
                // Recreate the graph once to let AVAudioEngine resolve the current default route.
                // This path runs before any buffers for the new stream are scheduled.
                #if DEBUG
                print("[AudioPlaybackController] Engine start failed; rebuilding output graph once.")
                #endif
                audioEngine.stop()
                audioEngine = AVAudioEngine()
                playerNode = AVAudioPlayerNode()
                audioEngine.attach(playerNode)
                audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: format)
                applyEffectivePlayerVolume()
                playerNode.pan = max(-1, min(1, balance))
                audioEngine.prepare()
                try audioEngine.start()
            }
        }
        refreshOutputDeviceName()
    }

    isolated deinit {
        progressTimer?.invalidate()
        volumePersistTask?.cancel()
        UserDefaults.standard.set(volume, forKey: PersistenceKeys.volume)
        UserDefaults.standard.set(softwareBoostDB, forKey: PersistenceKeys.softwareBoostDB)
        initialRAMReadTask?.cancel()
        ramReadTask?.cancel()
        peakLoadTask?.cancel()
        audioEngine.mainMixerNode.removeTap(onBus: 0)
        playerNode.stop()
        audioEngine.stop()
        activeDirectDecoder?.close()
        ramCacheManager.purge()
        if let block = outputDeviceListenerBlock {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            _ = AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                       &address, DispatchQueue.main, block)
        }
    }

    private func registerOutputDeviceListener() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task(priority: .userInitiated) { @MainActor [weak self] in
                self?.refreshOutputDeviceName()
            }
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                              &address, DispatchQueue.main, block) == noErr {
            outputDeviceListenerBlock = block
        }
    }

    /// Read the engine's actual output device, falling back to the system route before setup.
    func refreshOutputDeviceName() {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        if isEngineConfigured, let unit = audioEngine.outputNode.audioUnit {
            _ = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                     kAudioUnitScope_Global, 0, &device, &size)
        }
        if device == 0 {
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        }
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name)
        let resolved = status == noErr ? (name?.takeRetainedValue() as String? ?? "System Output") : "System Output"
        if outputDeviceName != resolved { outputDeviceName = resolved }
    }

    // MARK: - Progress Timer & Sample-Accurate Time Calculation

    private func startProgressTimer() {
        stopProgressTimer()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateProgressFromNode()
            }
        }
    }

    private func stopProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    private func updateProgressFromNode() {
        guard playbackState == .playing, isEngineConfigured else { return }
        if let nodeTime = playerNode.lastRenderTime,
           let playerTime = playerNode.playerTime(forNodeTime: nodeTime),
           playerTime.sampleRate > 0 {
            let elapsed = baseTimeOffset + (Double(max(0, playerTime.sampleTime)) / playerTime.sampleRate)
            let clamped = duration > 0 ? min(duration, max(0.0, elapsed)) : max(0.0, elapsed)
            if abs(self.currentTime - clamped) >= 0.04 {
                self.currentTime = clamped
            }
        }
    }

    // MARK: - Formatters

    public var formattedCurrentTime: String {
        formatTime(currentTime)
    }

    public var formattedDuration: String {
        formatTime(duration)
    }

    public var formattedRAMAllocatedMB: String {
        let mb = Double(ramBytesAllocated) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", mb)
    }

    public var formattedReadSpeed: String {
        if isDriveSpunDown || currentReadSpeedMultiplier < 0.05 {
            return "0.0x (0 RPM)"
        }
        let mbps = currentMBPerSecond
        return String(format: "%.1fx (%.2f MB/s)", currentReadSpeedMultiplier, mbps)
    }

    /// Returns sample-accurate playback time directly from `playerNode` without mutating `@Published` state.
    public func livePlaybackTime() -> TimeInterval {
        if playbackState == .playing,
           isEngineConfigured,
           let nodeTime = playerNode.lastRenderTime,
           let playerTime = playerNode.playerTime(forNodeTime: nodeTime),
           playerTime.sampleRate > 0 {
            let elapsed = baseTimeOffset + (Double(max(0, playerTime.sampleTime)) / playerTime.sampleRate)
            return duration > 0 ? min(duration, max(0.0, elapsed)) : max(0.0, elapsed)
        }
        return currentTime
    }

    /// Returns a sliding window of `pointCount` mono PCM samples around the current playhead time for the oscilloscope.
    public func currentOscilloscopeSlice(windowSeconds: Double = 0.04, pointCount: Int = 220, latencyMilliseconds: Double = 0) -> [Float] {
        guard pointCount > 1 else { return [] }
        let time = max(0, VisualizerTiming.adjustedTime(livePlaybackTime(), latencyMilliseconds: latencyMilliseconds))

        // 1. Try reading directly from the in-memory RAM cache (works in .hiFi, .ultraHiFi, and pinned .standard chunks)
        let ramSlice = ramCacheManager.oscilloscopeSlice(
            trackIndex: currentTrackIndex,
            centerTime: time,
            windowSeconds: windowSeconds,
            pointCount: pointCount
        )
        if !ramSlice.isEmpty && ramSlice.contains(where: { $0 != 0 }) {
            return ramSlice
        }

        // 2. Fallback to the currently scheduled in-flight audio buffers (for uncached .standard live stream)
        guard !inFlightScopeSegments.isEmpty else { return ramSlice }
        let sr = inFlightScopeSegments.first?.sampleRate ?? 44_100.0
        let centerFrame = Int64(max(0.0, time) * sr)
        let windowFrames = max(Int64(pointCount), Int64(windowSeconds * sr))
        let startFrame = max(0, centerFrame - windowFrames / 2)
        return Self.scopeSlice(from: inFlightScopeSegments, startFrame: startFrame,
                               windowFrames: windowFrames, pointCount: pointCount)
    }

    /// Scheduled buffers are ordered, non-overlapping frame ranges within a playback session.
    /// Scan each overlapping segment once while output sample positions advance monotonically.
    nonisolated static func scopeSlice(from segments: [InFlightScopeSegment], startFrame: Int64,
                                      windowFrames: Int64, pointCount: Int) -> [Float] {
        guard pointCount > 1 else { return [] }
        let endFrame = startFrame + windowFrames
        let overlapping = segments.filter {
            $0.startFrame <= endFrame && $0.startFrame + Int64($0.frameCount) > startFrame
        }
        let span = Double(windowFrames)
        var output = [Float](repeating: 0.0, count: pointCount)
        var segIdx = 0
        for i in 0..<pointCount {
            let targetFrame = startFrame + Int64((Double(i) / Double(pointCount - 1)) * span)
            while segIdx < overlapping.count,
                  targetFrame >= overlapping[segIdx].startFrame + Int64(overlapping[segIdx].frameCount) {
                segIdx += 1
            }
            guard segIdx < overlapping.count else { break }
            let seg = overlapping[segIdx]
            let idx = Int(targetFrame - seg.startFrame)
            if idx >= 0 && idx < seg.monoSamples.count {
                output[i] = seg.monoSamples[idx]
            }
        }
        return output
    }

    private func formatTime(_ time: TimeInterval) -> String {
        guard time >= 0, !time.isNaN, !time.isInfinite else { return "00:00" }
        let total = Int(time.rounded())
        let m = total / 60
        let s = total % 60
        return String(format: "%02d:%02d", m, s)
    }

    private func refreshTrackPeaks() {
        peakLoadTask?.cancel()
        lastSyncedPeaksRevision = 0
        lastPeaksSyncTime = 0
        lastPeaksSyncWasComplete = false
        lastSyncedPeaksTrackIndex = currentTrackIndex
        guard let track = currentTrack else {
            currentTrackPeaks = []
            return
        }

        // The RAM ingester is the sole reader, including before its first chunk arrives.
        if engineMode != .standard {
            if let updated = ramCacheManager.peaksIfUpdated(forTrackIndex: currentTrackIndex, afterRevision: 0) {
                lastSyncedPeaksRevision = updated.revision
                currentTrackPeaks = updated.peaks
            } else {
                currentTrackPeaks = Array(repeating: 0, count: WaveformPeakAnalyzer.defaultBucketCount)
            }
            return
        }

        // Check in-memory cache
        if let cached = WaveformPeakAnalyzer.shared.cachedPeaks(for: track.fileURL) {
            currentTrackPeaks = cached
            return
        }

        // Default to empty array of default bucket count until background decode finishes
        currentTrackPeaks = Array(repeating: 0.0, count: WaveformPeakAnalyzer.defaultBucketCount)

        peakLoadTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            let peaks = await WaveformPeakAnalyzer.shared.loadPeaksAsynchronously(for: track)
            if !Task.isCancelled && self.currentTrack?.fileURL == track.fileURL {
                self.currentTrackPeaks = peaks
            }
        }
    }
}
