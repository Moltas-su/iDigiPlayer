import Foundation
import AVFoundation
import Accelerate
import Combine
import os

enum VisualizerTiming {
    static func adjustedTime(_ time: Double, latencyMilliseconds: Double) -> Double {
        let milliseconds = latencyMilliseconds.isFinite ? min(250, max(-100, latencyMilliseconds)) : 0
        return time - milliseconds / 1000
    }
}

/// Timestamped PCM history. Drawing advances through audio time, independently of
/// AVAudioEngine's tap batch size/cadence. The audio callback never waits for UI.
final class VisualizerSamples: @unchecked Sendable {
    private let lock = NSLock()
    private let captureGate: OSAllocatedUnfairLock<Bool>
    // Covers a 250 ms window plus 250 ms delay at up to 192 kHz.
    private var history = [Float](repeating: 0, count: 131_072)
    private var writeIndex = 0
    private var count = 0
    private var sampleRate = 44_100.0
    private var endTime = 0.0

    init(captureEnabled: Bool = true) {
        self.captureGate = OSAllocatedUnfairLock(initialState: captureEnabled)
    }

    static var hostSeconds: Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }

    func setCaptureEnabled(_ enabled: Bool) {
        let changed = captureGate.withLock { state -> Bool in
            guard state != enabled else { return false }
            state = enabled
            return true
        }
        if changed {
            reset()
        }
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        count = 0
        writeIndex = 0
        endTime = 0
    }

    /// Live taps deliver an already-recorded batch. Replay it across the next
    /// batch interval rather than repeatedly clamping snapshots to its past end.
    func captureLive(_ buffer: AVAudioPCMBuffer, firstFrameTime: Double?,
                     deliveryTime: Double = VisualizerSamples.hostSeconds) {
        guard captureGate.withLock({ $0 }) else { return }
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        let start = firstFrameTime.map { $0 + duration } ?? deliveryTime
        capture(buffer, at: start)
    }

    func capture(_ buffer: AVAudioPCMBuffer, at startTime: Double) {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 1,
              startTime.isFinite, buffer.format.sampleRate > 0,
              lock.try() else { return }
        defer { lock.unlock() }
        let rate = buffer.format.sampleRate
        let gap = startTime - endTime
        if rate != sampleRate || abs(gap) > 0.35 {
            count = 0
            writeIndex = 0
        }
        // Keep contiguous PCM on its sample clock through normal host-time jitter (<= 25 ms),
        // and gently re-anchor endTime when clock drift or late tap delivery exceeds 25 ms
        // without wiping the waveform history.
        let contiguousStart: Double
        if count == 0 {
            contiguousStart = startTime
        } else if abs(gap) <= 0.025 {
            contiguousStart = endTime
        } else {
            contiguousStart = endTime + gap * 0.25
        }
        sampleRate = rate
        let frames = Int(buffer.frameLength)
        let stride = Int(buffer.stride)
        // Bound work even if a device supplies an unusually large tap buffer.
        for frame in max(0, frames - history.count)..<frames {
            history[writeIndex] = channels[0][frame * stride]
            writeIndex = (writeIndex + 1) % history.count
        }
        count = min(history.count, count + frames)
        endTime = contiguousStart + Double(frames) / rate
    }

    func snapshot(at time: Double = VisualizerSamples.hostSeconds,
                  windowSeconds: Double = 0.04, pointCount: Int = 512,
                  latencyMilliseconds: Double = 0) -> [Float] {
        guard time.isFinite, windowSeconds.isFinite, windowSeconds > 0,
              pointCount > 1, pointCount <= 4096 else { return [] }
        let time = VisualizerTiming.adjustedTime(time, latencyMilliseconds: latencyMilliseconds)
        var output = [Float](repeating: 0, count: pointCount)
        lock.lock()
        defer { lock.unlock() }
        guard count > 1, time <= endTime + 0.5 else { return output }
        let firstTime = endTime - Double(count) / sampleRate
        let lastTime = min(time, endTime - 1 / sampleRate)
        let firstIndex = (writeIndex - count + history.count) % history.count
        for i in output.indices {
            let targetTime = lastTime - windowSeconds + Double(i) * windowSeconds / Double(pointCount - 1)
            let position = (targetTime - firstTime) * sampleRate
            guard position >= 0, position <= Double(count - 1) + 0.0001 else { continue }
            let lower = min(count - 1, Int(position))
            let upper = min(count - 1, lower + 1)
            let fraction = Float(position - Double(lower))
            let a = history[(firstIndex + lower) % history.count]
            let b = history[(firstIndex + upper) % history.count]
            output[i] = a + (b - a) * fraction
        }
        return output
    }
}

/// AVFoundation's internal `AVAudioPlayerNode` file/segment worker runs at `.default` QoS and
/// `playerNode.stop()` synchronously joins it. Running this serial transport queue strictly at
/// `.default` QoS with detached/noQoS work items prevents QoS propagation from `@MainActor` or
/// `.userInitiated` tasks and eliminates Thread Performance Checker priority inversions.
private final class DigitalAudioTransport: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.iDigiPlayer.digitalTransport", qos: .default)
    private lazy var engine = AVAudioEngine()
    private lazy var node = AVAudioPlayerNode()
    let visualizerSamples = VisualizerSamples(captureEnabled: false)
    private var visualizerTapInstalled = false

    func setVisualizerEnabled(_ enabled: Bool) {
        visualizerSamples.setCaptureEnabled(enabled)
    }

    private func ensureVisualizerTapInstalled() {
        guard attached, !visualizerTapInstalled, !engine.isRunning else { return }
        let mailbox = visualizerSamples
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, time in
            mailbox.captureLive(buffer, firstFrameTime: time.isHostTimeValid
                ? AVAudioTime.seconds(forHostTime: time.hostTime) : nil)
        }
        visualizerTapInstalled = true
    }

    private var attached = false
    private var format: AVAudioFormat?
    private var file: AVAudioFile?
    private var startFrame: AVAudioFramePosition = 0
    private var sampleRate = 44_100.0
    private var volume: Float = 1
    private var balance: Float = 0

    private func enqueue(_ work: @escaping @Sendable () -> Void) {
        let item = DispatchWorkItem(qos: .unspecified, flags: [.detached, .noQoS], block: work)
        queue.async(execute: item)
    }

    func currentQueueQoS() async -> qos_class_t {
        await withCheckedContinuation { continuation in
            enqueue {
                continuation.resume(returning: qos_class_self())
            }
        }
    }

    func setLevels(volume: Float, balance: Float) {
        enqueue {
            self.volume = volume
            self.balance = balance
            self.node.volume = volume
            self.node.pan = balance
        }
    }

    func stop(shutdown: Bool = false) {
        enqueue {
            if self.format != nil { self.node.stop() }
            self.file = nil
            if shutdown && self.engine.isRunning { self.engine.stop() }
        }
    }

    func pause(_ completion: @escaping @Sendable (Double?) -> Void) {
        enqueue {
            let time = self.progress()
            self.node.pause()
            completion(time)
        }
    }

    func resume() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            enqueue {
                do {
                    if !self.engine.isRunning { try self.engine.start() }
                    self.node.play()
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func prepareEngineForFormat(_ format: AVAudioFormat) {
        let outputDeviceID = CoreAudioSampleRateController.defaultOutputDeviceID()
        let currentDeviceRate = outputDeviceID.flatMap { CoreAudioSampleRateController.currentNominalSampleRate(of: $0) }

        let needsHardwareSwitch: Bool = {
            guard CoreAudioSampleRateController.isAutoMatchEnabled,
                  let deviceID = outputDeviceID,
                  let currentRate = currentDeviceRate else {
                return false
            }
            let ranges = CoreAudioSampleRateController.supportedNominalSampleRateRanges(of: deviceID)
            let target = CoreAudioSampleRateController.bestSupportedSampleRate(for: format.sampleRate, supportedRanges: ranges) ?? format.sampleRate
            return abs(currentRate - target) > 1.0
        }()

        let resolvedHardwareRate: Double? = {
            if needsHardwareSwitch {
                if self.visualizerTapInstalled {
                    self.engine.mainMixerNode.removeTap(onBus: 0)
                    self.visualizerTapInstalled = false
                }
                if self.attached && self.format != nil {
                    self.node.stop()
                }
                if self.engine.isRunning {
                    self.engine.stop()
                }
                self.engine.reset()
                let match = CoreAudioSampleRateController.matchDefaultOutputDevice(to: format.sampleRate)
                return match.appliedRate > 0 ? match.appliedRate : currentDeviceRate
            }
            return currentDeviceRate
        }()

        let engineOutputRate = self.attached ? self.engine.outputNode.outputFormat(forBus: 0).sampleRate : 0
        let outputGraphRateStale = self.attached
            && resolvedHardwareRate != nil
            && abs(engineOutputRate - (resolvedHardwareRate ?? engineOutputRate)) > 1.0

        if needsHardwareSwitch || outputGraphRateStale {
            if self.visualizerTapInstalled {
                self.engine.mainMixerNode.removeTap(onBus: 0)
                self.visualizerTapInstalled = false
            }
            if self.attached && self.format != nil {
                self.node.stop()
            }
            if self.engine.isRunning {
                self.engine.stop()
            }
            self.engine = AVAudioEngine()
            self.node = AVAudioPlayerNode()
            self.attached = false
            self.format = nil
        }

        if !self.attached {
            self.engine.attach(self.node)
            self.attached = true
        }
        if self.format != nil {
            self.node.stop()
        }
        if self.format?.sampleRate != format.sampleRate || self.format?.channelCount != format.channelCount {
            if self.engine.isRunning { self.engine.stop() }
            self.engine.disconnectNodeOutput(self.node)
            self.engine.connect(self.node, to: self.engine.mainMixerNode, format: format)
            self.engine.connect(self.engine.mainMixerNode, to: self.engine.outputNode, format: nil)
            self.format = format
        }
    }

    func start(url: URL, time: Double, ended: @escaping @Sendable () -> Void) async throws -> Double {
        try await withCheckedThrowingContinuation { continuation in
            enqueue {
                do {
                    let file = try AVAudioFile(forReading: url)
                    let format = file.processingFormat
                    self.prepareEngineForFormat(format)
                    self.ensureVisualizerTapInstalled()
                    self.file = file
                    self.sampleRate = format.sampleRate
                    self.startFrame = max(0, min(file.length, AVAudioFramePosition(time * format.sampleRate)))
                    let remaining = AVAudioFrameCount(max(0, file.length - self.startFrame))
                    self.node.volume = self.volume
                    self.node.pan = self.balance
                    if !self.engine.isRunning {
                        self.engine.prepare()
                        try self.engine.start()
                    }
                    if remaining > 0 {
                        self.node.scheduleSegment(file, startingFrame: self.startFrame, frameCount: remaining,
                            at: nil, completionCallbackType: .dataPlayedBack) { _ in ended() }
                        self.node.play()
                    }
                    continuation.resume(returning: Double(file.length) / max(1, format.sampleRate))
                    if remaining == 0 { ended() }
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func readProgress(_ completion: @escaping @Sendable (Double?) -> Void) {
        enqueue { completion(self.progress()) }
    }

    private func progress() -> Double? {
        guard file != nil, let nodeTime = node.lastRenderTime,
              let playerTime = node.playerTime(forNodeTime: nodeTime), playerTime.sampleRate > 0 else { return nil }
        return Double(max(0, startFrame + playerTime.sampleTime)) / sampleRate
    }
}

@MainActor
public final class DigitalAudioPlayerEngine: ObservableObject {

    public struct VolumeLevels: Equatable, Sendable {
        public let volume: Float
        public let balance: Float
        public let isMuted: Bool
    }

    public let currentTimePublisher = CurrentValueSubject<TimeInterval, Never>(0.0)
    public let volumeLevelsPublisher = CurrentValueSubject<VolumeLevels, Never>(
        VolumeLevels(volume: 1.0, balance: 0.0, isMuted: false)
    )

    @Published public private(set) var playbackState: PlaybackState = .stopped
    @Published public private(set) var isBuffering: Bool = false
    @Published public private(set) var queue: [DigitalTrack] = []
    @Published public private(set) var currentQueueIndex: Int = 0
    @Published public private(set) var currentTrack: DigitalTrack?
    public private(set) var currentTrackPeaks: [Float] = []
    public private(set) var currentTime: TimeInterval = 0.0 {
        didSet {
            if abs(currentTime - oldValue) >= 0.02 || (currentTime == 0.0 && oldValue != 0.0) {
                currentTimePublisher.send(currentTime)
            }
        }
    }
    @Published public private(set) var duration: TimeInterval = 0.0
    @Published public private(set) var errorMessage: String?

    public var volume: Float = 1.0 {
        didSet {
            let clamped = volume.isFinite ? max(0.0, min(1.0, volume)) : 1.0
            if volume != clamped { volume = clamped; return }
            applyEffectiveVolume()
            emitVolumeLevels()
        }
    }
    @Published public var isMuted: Bool = false {
        didSet {
            applyEffectiveVolume()
            emitVolumeLevels()
        }
    }
    public var balance: Float = 0.0 {
        didSet {
            let clamped = balance.isFinite ? max(-1.0, min(1.0, balance)) : 0.0
            if balance != clamped { balance = clamped; return }
            applyEffectiveVolume()
            emitVolumeLevels()
        }
    }

    private var lastDispatchedVolume: Float = -1
    private var lastDispatchedBalance: Float = -2

    public var onPlaybackStarted: (() -> Void)?
    public var onTrackScrobbled: ((DigitalTrack) -> Void)?
    public weak var offlineDownloads: OfflineDownloadManager?

    private let transport = DigitalAudioTransport()

    private var visualizerEnabled = false
    func setVisualizerEnabled(_ enabled: Bool) {
        guard visualizerEnabled != enabled else { return }
        visualizerEnabled = enabled
        transport.setVisualizerEnabled(enabled)
    }
    func visualizerSnapshot(windowSeconds: Double = 0.04, latencyMilliseconds: Double = 0) -> [Float] {
        transport.visualizerSamples.snapshot(windowSeconds: windowSeconds, latencyMilliseconds: latencyMilliseconds)
    }

    private var hasPreparedAudio = false
    private var activeSessionID: UInt64 = 0

    private var playbackClients: [UUID: Task<NavidromeClient, Never>] = [:]
    private var navidromeClients: [UUID: NavidromeClient] = [:]
    private var inFlightStreamDownloads: [String: Task<URL, Error>] = [:]
    private let streamCacheDir: URL
    private static let maxCachedStreamFiles: Int = 24
    private var activeStreamTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var progressTimer: Timer?
    private var hasScrobbledCurrentTrack: Bool = false

    public init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.streamCacheDir = caches.appendingPathComponent("com.iDigiPlayer.StreamCache", isDirectory: true)
    }

    isolated deinit {
        progressTimer?.invalidate()
        activeStreamTask?.cancel()
        prefetchTask?.cancel()
        for task in inFlightStreamDownloads.values {
            task.cancel()
        }
        transport.stop(shutdown: true)
    }

    public func registerNavidromeClient(_ client: NavidromeClient, forServerID serverID: UUID) {
        navidromeClients[serverID] = client
        playbackClients[serverID] = Task.detached(priority: .userInitiated) {
            await client.makePlaybackClient()
        }
    }

    public func loadQueue(_ tracks: [DigitalTrack], startAt index: Int = 0, autoPlay: Bool = true) {
        self.queue = tracks
        guard !tracks.isEmpty else {
            stop()
            currentTrack = nil
            currentQueueIndex = 0
            return
        }
        let clampedIndex = max(0, min(tracks.count - 1, index))
        selectTrack(at: clampedIndex, autoPlay: autoPlay)
    }

    public func selectTrack(at index: Int, autoPlay: Bool = true) {
        guard index >= 0 && index < queue.count else { return }
        tearDownActiveSession()

        currentQueueIndex = index
        let track = queue[index]
        currentTrack = track
        duration = track.duration
        currentTime = 0.0
        errorMessage = nil
        hasScrobbledCurrentTrack = false

        if autoPlay {
            startPlayback(for: track, fromTime: 0.0)
        } else {
            playbackState = .stopped
            isBuffering = false
        }
    }

    /// Applies updated MusicBrainz-enriched album/track metadata onto the live queue and
    /// active track without interrupting audio playback.
    public func applyEnrichedAlbumMetadata(_ enrichedAlbum: DigitalAlbum) {
        guard !enrichedAlbum.tracks.isEmpty else { return }
        let tracksByID = Dictionary(uniqueKeysWithValues: enrichedAlbum.tracks.map { ($0.id, $0) })

        var updatedQueue = queue
        var queueChanged = false
        for idx in updatedQueue.indices where updatedQueue[idx].albumID == enrichedAlbum.id {
            if let replacement = tracksByID[updatedQueue[idx].id] {
                if updatedQueue[idx] != replacement {
                    updatedQueue[idx] = replacement
                    queueChanged = true
                }
            } else if let byDiscTrack = enrichedAlbum.tracks.first(where: {
                $0.discNumber == updatedQueue[idx].discNumber && $0.trackNumber == updatedQueue[idx].trackNumber
            }) {
                if updatedQueue[idx] != byDiscTrack {
                    updatedQueue[idx] = byDiscTrack
                    queueChanged = true
                }
            }
        }
        if queueChanged {
            queue = updatedQueue
        }

        if let active = currentTrack, active.albumID == enrichedAlbum.id {
            if let replacement = tracksByID[active.id], active != replacement {
                currentTrack = replacement
            } else if currentQueueIndex >= 0, currentQueueIndex < updatedQueue.count,
                      updatedQueue[currentQueueIndex].id == active.id,
                      active != updatedQueue[currentQueueIndex] {
                currentTrack = updatedQueue[currentQueueIndex]
            }
        }
    }

    /// Updates star ratings on the active queue and now-playing track without interrupting playback.
    public func applyRatingUpdate(id: String, rating: Int, isAlbum: Bool) {
        let clamped = max(0, min(5, rating))
        var updatedQueue = queue
        var queueChanged = false
        for idx in updatedQueue.indices {
            let matches = isAlbum ? (updatedQueue[idx].albumID == id) : (updatedQueue[idx].id == id)
            if matches, !isAlbum, updatedQueue[idx].userRating != clamped {
                updatedQueue[idx] = updatedQueue[idx].withRating(clamped)
                queueChanged = true
            }
        }
        if queueChanged {
            queue = updatedQueue
        }
        if !isAlbum, let active = currentTrack, active.id == id, active.userRating != clamped {
            currentTrack = active.withRating(clamped)
        }
    }

    /// Applies updated playback stats onto the active queue and now-playing track.
    public func applyMediaStats(trackStats: [String: NavidromeMediaStats]) {
        guard !trackStats.isEmpty else { return }
        var updatedQueue = queue
        var queueChanged = false
        for idx in updatedQueue.indices {
            guard let stats = trackStats[updatedQueue[idx].id] else { continue }
            let next = updatedQueue[idx].withPlaybackStats(
                playCount: stats.playCount,
                lastPlayed: stats.lastPlayed,
                userRating: stats.userRating,
                isStarred: stats.isStarred
            )
            if next != updatedQueue[idx] {
                updatedQueue[idx] = next
                queueChanged = true
            }
        }
        if queueChanged {
            queue = updatedQueue
        }
        if let active = currentTrack, let stats = trackStats[active.id] {
            let next = active.withPlaybackStats(
                playCount: stats.playCount,
                lastPlayed: stats.lastPlayed,
                userRating: stats.userRating,
                isStarred: stats.isStarred
            )
            if next != active {
                currentTrack = next
            }
        }
    }

    public func togglePlayPause() {
        switch playbackState {
        case .playing: pause()
        case .paused, .stopped: play()
        }
    }

    public func play() {
        if playbackState == .playing { return }
        guard !queue.isEmpty else { return }

        if playbackState == .paused, hasPreparedAudio {
            onPlaybackStarted?()
            playbackState = .playing
            let sessionID = activeSessionID
            Task(priority: .userInitiated) { [weak self] in
                guard let self, self.activeSessionID == sessionID, self.playbackState == .playing else { return }
                do {
                    try await self.transport.resume()
                    guard self.activeSessionID == sessionID, self.playbackState == .playing else { return }
                    self.startProgressTimer()
                } catch {
                    guard self.activeSessionID == sessionID else { return }
                    self.playbackState = .stopped
                    self.errorMessage = error.localizedDescription
                }
            }
            return
        }

        if currentTrack == nil {
            currentQueueIndex = 0
            currentTrack = queue[0]
        }
        if let track = currentTrack {
            startPlayback(for: track, fromTime: currentTime)
        }
    }

    public func pause() {
        guard playbackState == .playing else { return }
        if isBuffering {
            tearDownActiveSession()
        } else {
            let sessionID = activeSessionID
            transport.pause { [weak self] time in
                Task(priority: .userInitiated) { @MainActor [weak self] in
                    guard let self, self.activeSessionID == sessionID, let time else { return }
                    self.currentTime = time
                }
            }
        }
        playbackState = .paused
        isBuffering = false
        stopProgressTimer()
    }

    public func stop() {
        tearDownActiveSession()
        transport.stop(shutdown: true)
        currentTime = 0.0
        playbackState = .stopped
        isBuffering = false
    }

    public func nextTrack() {
        guard !queue.isEmpty else { return }
        let nextIdx = currentQueueIndex + 1
        if nextIdx < queue.count {
            selectTrack(at: nextIdx, autoPlay: playbackState == .playing)
        } else {
            stop()
        }
    }

    public func previousTrack() {
        guard !queue.isEmpty else { return }
        if currentTime > 3.0 {
            seek(to: 0.0)
            return
        }
        let prevIdx = currentQueueIndex - 1
        if prevIdx >= 0 {
            selectTrack(at: prevIdx, autoPlay: playbackState == .playing)
        } else {
            seek(to: 0.0)
        }
    }

    public func seek(to targetSeconds: TimeInterval) {
        guard let track = currentTrack else { return }
        let effectiveDur = duration > 0 ? duration : track.duration
        let clamped = max(0.0, min(effectiveDur, targetSeconds))

        if playbackState == .playing {
            startPlayback(for: track, fromTime: clamped)
        } else {
            tearDownActiveSession()
            currentTime = clamped
        }
    }

    public func scrub(by deltaSeconds: TimeInterval) {
        guard let track = currentTrack else { return }
        let effectiveDur = duration > 0 ? duration : track.duration
        let target = max(0.0, min(effectiveDur, currentTime + deltaSeconds))
        seek(to: target)
    }

    public func adjustVolume(by delta: Float) {
        guard delta != 0 else { return }
        if delta > 0 && isMuted {
            isMuted = false
        }
        volume = max(0.0, min(1.0, volume + delta))
    }

    public func toggleMute() {
        isMuted.toggle()
    }

    public var formattedCurrentTime: String {
        guard currentTime >= 0, currentTime.isFinite else { return "00:00" }
        let s = Int(currentTime.rounded())
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    func transportQueueQoSForTesting() async -> qos_class_t {
        await transport.currentQueueQoS()
    }

    private func tearDownActiveSession() {
        activeSessionID &+= 1
        activeStreamTask?.cancel()
        activeStreamTask = nil
        stopProgressTimer()
        transport.stop()
        hasPreparedAudio = false
    }

    private func startPlayback(for track: DigitalTrack, fromTime startTime: TimeInterval) {
        tearDownActiveSession()
        onPlaybackStarted?()
        let sessionID = activeSessionID

        playbackState = .playing
        isBuffering = true
        currentTime = startTime
        errorMessage = nil

        activeStreamTask = Task(priority: .userInitiated) { @MainActor [weak self] in
            guard let self, self.activeSessionID == sessionID else { return }
            do {
                let playableURL = try await self.resolvePlayableFileURL(for: track)
                guard !Task.isCancelled, self.activeSessionID == sessionID else { return }

                let fileDuration = try await self.transport.start(url: playableURL, time: startTime) { [weak self] in
                    Task(priority: .userInitiated) { @MainActor [weak self] in
                        guard let self, self.activeSessionID == sessionID, self.playbackState == .playing else { return }
                        self.nextTrack()
                    }
                }
                guard !Task.isCancelled, self.activeSessionID == sessionID, self.playbackState == .playing else { return }
                self.hasPreparedAudio = true
                if fileDuration > 0 { self.duration = fileDuration }
                self.isBuffering = false
                self.startProgressTimer()

                self.prefetchNextTrackIfNeeded()
                self.reportNowPlayingIfNeeded(for: track)
            } catch {
                guard !Task.isCancelled, self.activeSessionID == sessionID else { return }
                self.isBuffering = false
                self.playbackState = .stopped
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func resolvePlayableFileURL(for track: DigitalTrack) async throws -> URL {
        switch track.source {
        case .local:
            guard let url = track.localFileURL, FileManager.default.fileExists(atPath: url.path) else {
                throw NSError(
                    domain: "iDigiPlayer.DigitalEngine",
                    code: 404,
                    userInfo: [NSLocalizedDescriptionKey: "Local file not found for '\(track.title)'."]
                )
            }
            return url

        case .navidrome(let serverID):
            if let managedOfflineURL = offlineDownloads?.localFileURL(forTrackID: track.id) {
                return managedOfflineURL
            }
            if let explicitLocalURL = track.localFileURL,
               FileManager.default.fileExists(atPath: explicitLocalURL.path) {
                return explicitLocalURL
            }

            let downloadKey = "\(serverID.uuidString)_\(track.id)"
            if let existingTask = inFlightStreamDownloads[downloadKey] {
                return try await existingTask.value
            }

            let client = await playbackClients[serverID]?.value
            guard let client else {
                throw NavidromeError.invalidServerURL
            }

            let streamCacheDir = self.streamCacheDir
            let maxCachedFiles = Self.maxCachedStreamFiles
            let downloadTask = Task.detached(priority: .userInitiated) { () -> URL in
                let fm = FileManager.default
                try fm.createDirectory(at: streamCacheDir, withIntermediateDirectories: true)
                let cfg = await client.config
                let ext = (cfg.streamFormat == .raw) ? track.fileExtension : cfg.streamFormat.rawValue
                let cachedFileURL = streamCacheDir.appendingPathComponent("\(serverID.uuidString)_\(track.id).\(ext)")

                if fm.fileExists(atPath: cachedFileURL.path),
                   let attrs = try? fm.attributesOfItem(atPath: cachedFileURL.path),
                   let size = attrs[.size] as? Int64, size > 4096 {
                    try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: cachedFileURL.path)
                    return cachedFileURL
                }

                let streamURL = try await client.streamURL(forTrackID: track.id)
                let (tempURL, response) = try await URLSession.shared.download(from: streamURL)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    try? fm.removeItem(at: tempURL)
                    throw NavidromeError.httpError(statusCode: http.statusCode)
                }

                try? fm.removeItem(at: cachedFileURL)
                try fm.moveItem(at: tempURL, to: cachedFileURL)
                Self.pruneStreamCacheDirectory(streamCacheDir, keepingAtMost: maxCachedFiles, protectedURL: cachedFileURL)
                return cachedFileURL
            }

            inFlightStreamDownloads[downloadKey] = downloadTask
            defer {
                inFlightStreamDownloads.removeValue(forKey: downloadKey)
            }
            return try await downloadTask.value
        }
    }

    nonisolated private static func pruneStreamCacheDirectory(_ directory: URL, keepingAtMost maxFiles: Int, protectedURL: URL) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ), urls.count > maxFiles else {
            return
        }
        let sorted = urls.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate > rDate
        }
        for staleURL in sorted.dropFirst(maxFiles) where staleURL != protectedURL {
            try? fm.removeItem(at: staleURL)
        }
    }

    private func prefetchNextTrackIfNeeded() {
        prefetchTask?.cancel()
        let nextIdx = currentQueueIndex + 1
        guard nextIdx < queue.count else { return }
        let nextTrack = queue[nextIdx]
        guard case .navidrome = nextTrack.source else { return }

        prefetchTask = Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            _ = try? await self.resolvePlayableFileURL(for: nextTrack)
        }
    }

    private func emitVolumeLevels() {
        let levels = VolumeLevels(volume: volume, balance: balance, isMuted: isMuted)
        if volumeLevelsPublisher.value != levels {
            volumeLevelsPublisher.send(levels)
        }
    }

    private func applyEffectiveVolume() {
        let effective = isMuted ? 0 : volume
        guard abs(effective - lastDispatchedVolume) >= 0.0005
            || effective == 0 || effective == 1
            || abs(balance - lastDispatchedBalance) >= 0.0005 else {
            return
        }
        lastDispatchedVolume = effective
        lastDispatchedBalance = balance
        transport.setLevels(volume: effective, balance: balance)
    }

    private func startProgressTimer() {
        stopProgressTimer()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task(priority: .userInitiated) { @MainActor [weak self] in
                self?.updateProgressFromNode()
            }
        }
    }

    private func stopProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    private func updateProgressFromNode() {
        guard playbackState == .playing else { return }
        let sessionID = activeSessionID
        transport.readProgress { [weak self] elapsed in
            Task(priority: .userInitiated) { @MainActor [weak self] in
                guard let self, self.activeSessionID == sessionID, self.playbackState == .playing,
                      let elapsed else { return }
                self.currentTime = self.duration > 0 ? min(self.duration, elapsed) : elapsed
                self.scrobbleIfNeeded()
            }
        }
    }

    private func scrobbleIfNeeded() {
        if !hasScrobbledCurrentTrack,
           duration >= 10.0,
           (currentTime >= max(5.0, duration * 0.5) || currentTime >= 240.0),
           let track = currentTrack,
           case .navidrome(let serverID) = track.source {
            hasScrobbledCurrentTrack = true
            let callback = onTrackScrobbled
            let client = navidromeClients[serverID]
            let trackID = track.id
            callback?(track)
            if let client {
                Task.detached(priority: .utility) {
                    try? await client.scrobble(trackID: trackID, submission: true)
                }
            }
        }
    }

    private func reportNowPlayingIfNeeded(for track: DigitalTrack) {
        guard case .navidrome(let serverID) = track.source,
              let client = navidromeClients[serverID]
        else {
            return
        }
        let trackID = track.id
        Task.detached(priority: .utility) {
            try? await client.scrobble(trackID: trackID, submission: false)
        }
    }
}
