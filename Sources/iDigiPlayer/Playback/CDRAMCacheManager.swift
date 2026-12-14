import Foundation
import AVFoundation
import Darwin

/// Snapshot of live RAM cache and optical drive telemetry published to `@MainActor`.
public struct CDRAMCacheTelemetry: Equatable, Sendable {
    public let ramCacheProgress: Double
    public let cachedTrackIDs: Set<Int>
    public let reportedHardwareSpeedKBps: UInt16
    public var reportedHardwareSpeedX: Double { Double(reportedHardwareSpeedKBps) / 176.4 }
    public let currentBytesPerSecond: Double
    public var currentReadSpeedMultiplier: Double { currentBytesPerSecond / 176_400.0 }
    public var currentMBPerSecond: Double { currentBytesPerSecond / 1_000_000.0 }
    public let totalDiscMBReadThisSession: Double
    public let averageSessionSpeedX: Double
    public let ramBytesAllocated: Int64
    public let isDriveSpunDown: Bool
    public let isCachingComplete: Bool
    public let hardwareSpeedControlStatus: String
    public let needsHardwareAuthorization: Bool

    public static let empty = CDRAMCacheTelemetry(
        ramCacheProgress: 0.0,
        cachedTrackIDs: [],
        reportedHardwareSpeedKBps: 0,
        currentBytesPerSecond: 0.0,
        totalDiscMBReadThisSession: 0,
        averageSessionSpeedX: 0,
        ramBytesAllocated: 0,
        isDriveSpunDown: true,
        isCachingComplete: false,
        hardwareSpeedControlStatus: OpticalHardwareSpeedResult.idle.statusDescription,
        needsHardwareAuthorization: OpticalHardwareSpeedResult.idle.needsAuthorization
    )
}

/// Manages single-laser optical disc ingestion into Unified Memory (RAM) for `.hiFi` and `.ultraHiFi` modes.
///
/// Key guarantees:
/// 1. **Single-Laser Ownership**: Only the background ingester ever reads from the physical CD; playback reads
///    exclusively from sector-indexed RAM chunks (`25` CD sectors = `14,700` stereo frames = `58,800` bytes per chunk).
/// 2. **True Wall-Clock Throughput Telemetry**: `currentReadSpeedMultiplier` is calculated strictly from a rolling
///    1.0-second wall-clock window of uncached bytes read from the optical drive divided by `176,400` bytes/sec (`1x` CD-DA),
///    with `F_NOCACHE` enabled on all descriptors and zero synthetic target smoothing.
/// 3. **Direct `/dev/rdiskX` Hardware Speed & Sector Control**: Keeps the raw character device (`/dev/rdiskX`) open for the
///    duration of the active caching session so `IOCDStorageFamily` honors `DKIOCCDSETSPEED` (`1,411 KB/s` `8.0x` for `.hiFi`,
///    `0xFFFF` `kCDSpeedMax` for `.ultraHiFi`), and uses raw `DKIOCCDREAD` sector bursts when `/dev/rdiskX` is open.
/// 4. **Zero-RPM Spin-Down & Clean Memory Release**: The instant 100% of chunks are in RAM, both the raw `/dev/rdiskX`
///    descriptor and any `cddafs` track descriptors are closed so the hardware spindle motor drops to 0 RPM (0 dB).
public final class CDRAMCacheManager: @unchecked Sendable {

    /// 25 Red Book CD sectors = 14,700 stereo frames = 58,800 bytes = 1/3 second at 44.1 kHz.
    public static let sectorsPerChunk: Int = 25
    public static let chunkFrames: Int = 14_700
    public static let redBook1xBytesPerSecond: Double = 176_400.0
    public static let hiFiTargetSpeedMultiplier: Double = 8.0 // ~8.0x (1,411 KB/s) whisper-quiet acoustic zone

    private final class TrackSlot {
        let trackIndex: Int
        let trackNumber: Int
        let fileURL: URL
        let sectorCount: Int
        var sampleRate: Double = 44_100.0
        var totalFrames: Int64
        var chunks: [Data?]
        var peaks: [Float] = Array(repeating: 0, count: WaveformPeakAnalyzer.defaultBucketCount)
        var peaksRevision: UInt64 = 0
        var cachedChunkCount: Int = 0
        var isEOFConfirmed: Bool = false

        var isFullyCached: Bool {
            !chunks.isEmpty && cachedChunkCount >= chunks.count
        }

        init(trackIndex: Int, track: AudioCDTrack) {
            self.trackIndex = trackIndex
            self.trackNumber = track.trackNumber
            self.fileURL = track.fileURL
            self.sectorCount = track.sectorCount

            let estimatedFrames: Int64
            if track.sectorCount > 0 {
                estimatedFrames = Int64(track.sectorCount) * 588
            } else if track.duration > 0 {
                estimatedFrames = Int64((track.duration * 44_100.0).rounded())
            } else {
                estimatedFrames = Int64(180 * 44_100)
            }
            let safeFrames = max(Int64(CDRAMCacheManager.chunkFrames), estimatedFrames)
            self.totalFrames = safeFrames
            let numChunks = max(1, Int((safeFrames + Int64(CDRAMCacheManager.chunkFrames) - 1) / Int64(CDRAMCacheManager.chunkFrames)))
            self.chunks = Array(repeating: nil, count: numChunks)
        }

        func reconcileTotalFrames(_ actualTotalFrames: Int64, sampleRate: Double) {
            guard !isEOFConfirmed, actualTotalFrames > 0 else { return }
            self.sampleRate = sampleRate
            self.totalFrames = actualTotalFrames
            let actualChunks = max(1, Int((actualTotalFrames + Int64(CDRAMCacheManager.chunkFrames) - 1) / Int64(CDRAMCacheManager.chunkFrames)))
            if actualChunks < chunks.count {
                var keptCached = 0
                for i in 0..<actualChunks where chunks[i] != nil {
                    keptCached += 1
                }
                chunks.removeSubrange(actualChunks..<chunks.count)
                cachedChunkCount = keptCached
            } else if actualChunks > chunks.count {
                chunks.append(contentsOf: Array(repeating: nil, count: actualChunks - chunks.count))
            }
            self.isEOFConfirmed = true
        }
    }

    private struct ChunkWaiter {
        let id: UUID
        let trackIndex: Int
        let chunkIndex: Int
        let continuation: CheckedContinuation<Bool, Never>
    }

    private struct RollingReadSample {
        let timestamp: CFAbsoluteTime
        let bytes: Int64
    }

    private let stateLock = NSLock()
    private let wakeCondition = NSCondition()

    private var sessionGeneration: UInt64 = 0
    private var mode: OpticalEngineMode = .standard
    private var slots: [TrackSlot] = []
    private var cachedTrackIDs: Set<Int> = []
    private var ramBytesAllocated: Int64 = 0
    private var currentBytesPerSecond: Double = 0.0
    private var sessionBytes: Int64 = 0
    private var sessionReadSeconds: Double = 0
    private var isDriveSpunDown: Bool = true
    private var isCachingComplete: Bool = false

    // Direct /dev/rdiskX hardware state (kept open during active caching so IOCDStorageFamily retains DKIOCCDSETSPEED)
    private var rawDeviceFD: Int32 = -1
    private var iokitTrackLBAs: [Int: Int] = [:]
    private var hardwareSpeedResult: OpticalHardwareSpeedResult = .idle
    private var hardwareRefreshPending = false
    private var speedPolicy = UltraHiFiSpeedPolicy()
    private var deviceNodes: (mntFromPath: String, rawDevPath: String, shortBSDName: String)?

    public func isConfigured(for tracks: [AudioCDTrack], mode: OpticalEngineMode) -> Bool {
        stateLock.withLock {
            self.mode == mode && !slots.isEmpty && slots.count == tracks.count
                && zip(slots, tracks).allSatisfy { $0.fileURL == $1.fileURL && $0.trackNumber == $1.trackNumber }
        }
    }


    // Cursor & reprioritization state
    private var pendingJumpTarget: (trackIndex: Int, chunkIndex: Int)?
    private var activePlayhead: (trackIndex: Int, chunkIndex: Int) = (0, 0)
    private var chunkWaiters: [ChunkWaiter] = []

    // Currently open single-laser decoder (at most 1 file descriptor open across the entire disc)
    private var openTrackIndex: Int?
    private var openDecoder: CDPCMStreamDecoder?
    private var isIngestRunning: Bool = false
    private var ingestFailure: String?
    public var failureMessage: String? { stateLock.withLock { ingestFailure } }

    private func failIngestion(generation: UInt64, message: String) {
        stateLock.lock()
        guard sessionGeneration == generation else { stateLock.unlock(); return }
        ingestFailure = message
        isIngestRunning = false
        currentBytesPerSecond = 0
        openDecoder?.close()
        openDecoder = nil
        openTrackIndex = nil
        if rawDeviceFD >= 0 { Darwin.close(rawDeviceFD); rawDeviceFD = -1 }
        let waiters = chunkWaiters
        chunkWaiters.removeAll()
        stateLock.unlock()
        #if DEBUG
        print("[CDRAMCacheManager] Ingestion stopped: \(message)")
        #endif
        for waiter in waiters { waiter.continuation.resume(returning: false) }
        emitTelemetry()
    }

    private let ingestQueue = DispatchQueue(label: "com.iDigiPlayer.ramCacheIngester", qos: .userInitiated)

    private let onTelemetryUpdate: @Sendable (CDRAMCacheTelemetry) -> Void

    public init(onTelemetryUpdate: @escaping @Sendable (CDRAMCacheTelemetry) -> Void) {
        self.onTelemetryUpdate = onTelemetryUpdate
    }

    deinit {
        purge()
    }

    // MARK: - Public Control API

    /// Starts, resumes, or pins the RAM cache session for the given tracks and mode.
    public func configureSession(
        tracks: [AudioCDTrack],
        mode: OpticalEngineMode,
        initialTrackIndex: Int = 0,
        initialFrameOffset: Int64 = 0
    ) {
        guard !tracks.isEmpty else {
            purge()
            return
        }

        guard mode == .hiFi || mode == .ultraHiFi else {
            pauseIngestionKeepingCache()
            return
        }

        stateLock.lock()
        let sameTracksLoaded = !slots.isEmpty
            && slots.count == tracks.count
            && zip(slots, tracks).allSatisfy { $0.fileURL == $1.fileURL && $0.trackNumber == $1.trackNumber }

        if sameTracksLoaded {
            let previousMode = self.mode
            self.mode = mode
            self.ingestFailure = nil
            let alreadyDone = self.isCachingComplete
            let running = self.isIngestRunning
            let existingFD = self.rawDeviceFD
            self.isDriveSpunDown = alreadyDone

            let clampedTrack = max(0, min(tracks.count - 1, initialTrackIndex))
            let startChunk = max(0, Int(initialFrameOffset) / Self.chunkFrames)
            let slot = slots[clampedTrack]
            let clampedChunk = min(max(0, slot.chunks.count - 1), startChunk)
            self.activePlayhead = (clampedTrack, clampedChunk)
            if !slot.isFullyCached && clampedChunk < slot.chunks.count && slot.chunks[clampedChunk] == nil {
                self.pendingJumpTarget = (clampedTrack, clampedChunk)
            }
            stateLock.unlock()

            if (previousMode != mode || existingFD < 0), !alreadyDone, let firstURL = tracks.first?.fileURL {
                applyAndStoreRawHardwareSpeed(forFileURL: firstURL, mode: mode)
            }
            wakeCondition.lock()
            wakeCondition.broadcast()
            wakeCondition.unlock()

            emitTelemetry()
            if !alreadyDone && !running {
                startIngestTaskIfNeeded(
                    initialTrackIndex: clampedTrack,
                    initialChunkIndex: clampedChunk
                )
            }
            return
        }

        // New disc or fresh session: reset and start ingesting
        teardownLocked()
        self.mode = mode
        self.slots = tracks.enumerated().map { idx, track in
            TrackSlot(trackIndex: idx, track: track)
        }
        self.isDriveSpunDown = false
        self.isCachingComplete = false
        let startChunk = max(0, Int(initialFrameOffset) / Self.chunkFrames)
        self.activePlayhead = (max(0, min(tracks.count - 1, initialTrackIndex)), startChunk)
        self.pendingJumpTarget = self.activePlayhead
        stateLock.unlock()

        if let firstURL = tracks.first?.fileURL {
            applyAndStoreRawHardwareSpeed(forFileURL: firstURL, mode: mode)
        }

        emitTelemetry()
        startIngestTaskIfNeeded(
            initialTrackIndex: max(0, min(tracks.count - 1, initialTrackIndex)),
            initialChunkIndex: startChunk
        )
    }

    /// Re-opens `/dev/rdiskX` and applies `DKIOCCDSETSPEED` immediately (used right after One-Time Hardware Authorization).
    public func refreshHardwareSpeedControl() {
        stateLock.lock()
        let firstURL = slots.first?.fileURL
        let currentMode = mode
        let done = isCachingComplete
        stateLock.unlock()

        guard let url = firstURL, currentMode != .standard, !done else {
            stateLock.lock()
            hardwareSpeedResult = .idle
            stateLock.unlock()
            emitTelemetry()
            return
        }

        applyAndStoreRawHardwareSpeed(forFileURL: url, mode: currentMode)
        wakeCondition.lock()
        wakeCondition.broadcast()
        wakeCondition.unlock()
        emitTelemetry()
    }

    /// Updates the mode on an active session: switching to `.standard` pins the RAM cache;
    /// switching back to `.hiFi` or `.ultraHiFi` resumes caching from the pinned state.
    public func setMode(_ newMode: OpticalEngineMode, tracks: [AudioCDTrack], currentTrackIndex: Int, currentFrame: Int64) {
        if newMode == .standard {
            pauseIngestionKeepingCache()
        } else {
            configureSession(
                tracks: tracks,
                mode: newMode,
                initialTrackIndex: currentTrackIndex,
                initialFrameOffset: currentFrame
            )
        }
    }

    /// Stops background optical ingestion and closes all device descriptors so `.standard` mode
    /// can access the drive freely, while keeping all cached audio chunks pinned in Unified Memory.
    public func pauseIngestionKeepingCache() {
        stateLock.lock()
        ingestFailure = nil
        sessionGeneration &+= 1
        isIngestRunning = false
        mode = .standard

        openDecoder?.close()
        openDecoder = nil
        openTrackIndex = nil

        if rawDeviceFD >= 0 {
            Darwin.close(rawDeviceFD)
            rawDeviceFD = -1
        }
        hardwareRefreshPending = false
        currentBytesPerSecond = 0.0
        isDriveSpunDown = true

        let waiters = chunkWaiters
        chunkWaiters.removeAll()
        stateLock.unlock()

        wakeCondition.lock()
        wakeCondition.broadcast()
        wakeCondition.unlock()

        for waiter in waiters {
            waiter.continuation.resume(returning: false)
        }

        emitTelemetry()
    }

    /// Immediately reprioritizes the single-laser ingester to `(trackIndex, startFrame)` when the user skips tracks or scrubs.
    public func reprioritize(toTrackIndex trackIndex: Int, startFrame: Int64) {
        let targetChunk = max(0, Int(startFrame) / Self.chunkFrames)
        var needsWake = false

        stateLock.lock()
        if trackIndex >= 0 && trackIndex < slots.count {
            let slot = slots[trackIndex]
            let clampedChunk = min(max(0, slot.chunks.count - 1), targetChunk)
            activePlayhead = (trackIndex, clampedChunk)
            if !slot.isFullyCached && (clampedChunk < slot.chunks.count && slot.chunks[clampedChunk] == nil) {
                pendingJumpTarget = (trackIndex, clampedChunk)
                needsWake = true
            }
        }
        stateLock.unlock()

        if needsWake {
            wakeCondition.lock()
            wakeCondition.broadcast()
            wakeCondition.unlock()
        }
    }

    /// Reads an `AVAudioPCMBuffer` of up to `frameCount` frames starting at `startFrame` for `trackIndex` strictly from RAM.
    /// If the corresponding chunk is not yet in RAM, reprioritizes the single-laser ingester and awaits chunk arrival.
    public func readBufferFromRAM(
        trackIndex: Int,
        startFrame: Int64,
        frameCount: Int,
        outputFormat: AVAudioFormat
    ) async -> AVAudioPCMBuffer? {
        let chunkIdx = max(0, Int(startFrame) / Self.chunkFrames)
        let intraChunkFrameOffset = max(0, Int(startFrame) % Self.chunkFrames)

        enum LookupResult {
            case outOfBounds
            case hit(Data)
            case missAndReprioritized
        }

        let initialResult: LookupResult = stateLock.withLock {
            guard trackIndex >= 0 && trackIndex < slots.count else {
                return .outOfBounds
            }
            let slot = slots[trackIndex]
            if startFrame >= slot.totalFrames || chunkIdx >= slot.chunks.count {
                return .outOfBounds
            }
            activePlayhead = (trackIndex, chunkIdx)
            if let existingData = slot.chunks[chunkIdx] {
                return .hit(existingData)
            }
            pendingJumpTarget = (trackIndex, chunkIdx)
            return .missAndReprioritized
        }

        switch initialResult {
        case .outOfBounds:
            return nil
        case .hit(let existingData):
            return CDPCMStreamDecoder.makePCMBuffer(
                fromInt16LEStereoData: existingData,
                frameOffset: intraChunkFrameOffset,
                frameCount: min(frameCount, Self.chunkFrames - intraChunkFrameOffset),
                outputFormat: outputFormat
            )
        case .missAndReprioritized:
            signalWakeCondition()
        }

        // Wait for the ingester to deliver this chunk
        let arrived = await waitForChunk(trackIndex: trackIndex, chunkIndex: chunkIdx)
        guard arrived else { return nil }

        let fetchedData: Data? = stateLock.withLock {
            guard trackIndex >= 0 && trackIndex < slots.count else { return nil }
            let updatedSlot = slots[trackIndex]
            guard chunkIdx < updatedSlot.chunks.count else { return nil }
            return updatedSlot.chunks[chunkIdx]
        }

        guard let chunkData = fetchedData else { return nil }

        return CDPCMStreamDecoder.makePCMBuffer(
            fromInt16LEStereoData: chunkData,
            frameOffset: intraChunkFrameOffset,
            frameCount: min(frameCount, Self.chunkFrames - intraChunkFrameOffset),
            outputFormat: outputFormat
        )
    }

    private func signalWakeCondition() {
        wakeCondition.lock()
        wakeCondition.broadcast()
        wakeCondition.unlock()
    }

    /// Returns the known sample rate and total frames for `trackIndex`.
    public func trackFormatInfo(trackIndex: Int) -> (sampleRate: Double, totalFrames: Int64)? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard trackIndex >= 0 && trackIndex < slots.count else { return nil }
        return (slots[trackIndex].sampleRate, slots[trackIndex].totalFrames)
    }

    /// Returns the accumulated downsampled peak envelope for `trackIndex`.
    public func peaks(forTrackIndex trackIndex: Int) -> [Float] {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard trackIndex >= 0 && trackIndex < slots.count else { return [] }
        return slots[trackIndex].peaks
    }

    /// Returns the accumulated peak envelope and its revision for `trackIndex` only if it has changed since `lastRevision`.
    public func peaksIfUpdated(forTrackIndex trackIndex: Int, afterRevision lastRevision: UInt64) -> (peaks: [Float], revision: UInt64)? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard trackIndex >= 0 && trackIndex < slots.count else { return nil }
        let slot = slots[trackIndex]
        guard slot.peaksRevision != lastRevision, slot.peaksRevision > 0 else { return nil }
        return (slot.peaks, slot.peaksRevision)
    }

    /// Extracts a mono-mixed sliding window of `pointCount` normalized Float samples in `[-1.0, 1.0]`
    /// centered at `centerTime` directly from cached 16-bit PCM RAM chunks without any disk I/O.
    public func oscilloscopeSlice(
        trackIndex: Int,
        centerTime: TimeInterval,
        windowSeconds: Double = 0.04,
        pointCount: Int = 220
    ) -> [Float] {
        guard pointCount > 1, windowSeconds > 0 else { return [] }
        stateLock.lock()
        guard trackIndex >= 0 && trackIndex < slots.count else {
            stateLock.unlock()
            return []
        }
        let slot = slots[trackIndex]
        let sampleRate = slot.sampleRate > 0 ? slot.sampleRate : 44_100.0
        let totalFrames = slot.totalFrames
        guard totalFrames > 0 else {
            stateLock.unlock()
            return []
        }

        let centerFrame = Int64(max(0.0, centerTime) * sampleRate)
        let windowFrames = max(Int64(pointCount), Int64(windowSeconds * sampleRate))
        let startFrame = max(0, min(max(0, totalFrames - windowFrames), centerFrame - windowFrames / 2))
        let endFrame = min(totalFrames, startFrame + windowFrames)
        guard endFrame > startFrame else {
            stateLock.unlock()
            return []
        }

        let firstChunkIdx = max(0, Int(startFrame) / Self.chunkFrames)
        let lastChunkIdx = max(0, Int(endFrame - 1) / Self.chunkFrames)
        guard firstChunkIdx < slot.chunks.count else {
            stateLock.unlock()
            return []
        }

        // Copy only the 1 or 2 `Data` chunk structs (O(1) COW reference copy) before unlocking
        let firstChunkData = slot.chunks[firstChunkIdx]
        let secondChunkData = (lastChunkIdx != firstChunkIdx && lastChunkIdx < slot.chunks.count)
            ? slot.chunks[lastChunkIdx]
            : nil
        stateLock.unlock()

        guard firstChunkData != nil || secondChunkData != nil else { return [] }

        var output = [Float](repeating: 0.0, count: pointCount)
        let span = Double(endFrame - startFrame)
        let scale: Float = 1.0 / 32768.0

        for i in 0..<pointCount {
            let targetFrame = startFrame + Int64((Double(i) / Double(pointCount - 1)) * span)
            let cIdx = Int(targetFrame) / Self.chunkFrames
            let intraFrame = Int(targetFrame) % Self.chunkFrames
            let byteOffset = intraFrame * 4

            let chunkData: Data? = (cIdx == firstChunkIdx) ? firstChunkData : ((cIdx == lastChunkIdx) ? secondChunkData : nil)
            if let data = chunkData, byteOffset + 4 <= data.count {
                data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    let int16Ptr = base.advanced(by: byteOffset).assumingMemoryBound(to: Int16.self)
                    let l = Float(Int16(littleEndian: int16Ptr[0])) * scale
                    let r = Float(Int16(littleEndian: int16Ptr[1])) * scale
                    output[i] = 0.5 * (l + r)
                }
            }
        }
        return output
    }

    /// Immediately stops background ingestion, closes all POSIX file descriptors (including `/dev/rdiskX`), and frees all allocated RAM.
    public func purge() {
        stateLock.lock()
        teardownLocked()
        stateLock.unlock()

        wakeCondition.lock()
        wakeCondition.broadcast()
        wakeCondition.unlock()

        onTelemetryUpdate(.empty)
    }

    // MARK: - Internal Teardown & Waiters

    private func teardownLocked() {
        ingestFailure = nil
        sessionGeneration &+= 1
        isIngestRunning = false

        openDecoder?.close()
        openDecoder = nil
        openTrackIndex = nil

        if rawDeviceFD >= 0 {
            Darwin.close(rawDeviceFD)
            rawDeviceFD = -1
        }
        iokitTrackLBAs.removeAll()
        hardwareSpeedResult = .idle
        hardwareRefreshPending = false
        speedPolicy = UltraHiFiSpeedPolicy()
        deviceNodes = nil

        slots.removeAll(keepingCapacity: false)
        cachedTrackIDs.removeAll()
        ramBytesAllocated = 0
        sessionBytes = 0
        sessionReadSeconds = 0
        currentBytesPerSecond = 0.0
        isDriveSpunDown = true
        isCachingComplete = false
        pendingJumpTarget = nil

        let waiters = chunkWaiters
        chunkWaiters.removeAll()
        for waiter in waiters {
            waiter.continuation.resume(returning: false)
        }
    }

    private func applyAndStoreRawHardwareSpeed(forFileURL fileURL: URL, mode: OpticalEngineMode) {
        stateLock.withLock { hardwareRefreshPending = true }
    }

    /// Called only by the single ingest worker, between reads. No cache lock spans helper/IOKit work.
    private func applyPendingHardwareSpeed(generation: UInt64, next: (trackIndex: Int, chunkIndex: Int)) {
        stateLock.lock()
        guard sessionGeneration == generation, let url = slots.first?.fileURL else { stateLock.unlock(); return }
        if !hardwareRefreshPending && (rawDeviceFD < 0 || mode != .ultraHiFi) {
            stateLock.unlock()
            return
        }
        let lba = (iokitTrackLBAs[slots[next.trackIndex].trackNumber] ?? 0) + next.chunkIndex * Self.sectorsPerChunk
        let requestedMode = mode
        let target = requestedMode == .ultraHiFi ? speedPolicy.target(lba: lba) : OpticalHardwareControl.targetSpeedKBps(for: requestedMode)
        guard hardwareRefreshPending || (rawDeviceFD >= 0 && hardwareSpeedResult.requestedSpeedKBps != target) else {
            stateLock.unlock(); return
        }
        hardwareRefreshPending = false
        let hadFD = rawDeviceFD >= 0
        let fd = hadFD ? Darwin.dup(rawDeviceFD) : -1
        let cachedNodes = deviceNodes
        stateLock.unlock()
        // Never reopen a device merely because duplicating its existing descriptor failed.
        if hadFD && fd < 0 { return }
        let nodes = cachedNodes ?? OpticalHardwareControl.resolveCDDeviceNodes(forFileURL: url)
        let result = OpticalHardwareControl.openRawDeviceAndApplySpeed(
            forFileURL: url, mode: requestedMode, existingRawFD: fd,
            overrideSpeedKBps: target, cachedDeviceNodes: nodes)
        let lbas = !hadFD ? nodes.map { OpticalHardwareControl.readIOCDMediaTrackStartLBAs(shortBSDName: $0.shortBSDName) } : nil
        stateLock.lock()
        defer { stateLock.unlock() }
        guard sessionGeneration == generation else {
            if result.rawDeviceFD >= 0 { Darwin.close(result.rawDeviceFD) }
            return
        }
        if hadFD {
            // The original session descriptor stays open; dup refers to that same open device.
            if fd >= 0 { Darwin.close(fd) }
        } else {
            rawDeviceFD = result.rawDeviceFD
        }
        deviceNodes = nodes
        hardwareSpeedResult = result
        if let lbas { iokitTrackLBAs = lbas }
    }

    private func waitForChunk(trackIndex: Int, chunkIndex: Int) async -> Bool {
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                registerChunkWaiter(
                    id: waiterID,
                    trackIndex: trackIndex,
                    chunkIndex: chunkIndex,
                    continuation: continuation
                )
            }
        } onCancel: {
            self.cancelWaiter(id: waiterID)
        }
    }

    private func registerChunkWaiter(
        id: UUID,
        trackIndex: Int,
        chunkIndex: Int,
        continuation: CheckedContinuation<Bool, Never>
    ) {
        stateLock.lock()
        guard trackIndex >= 0 && trackIndex < slots.count else {
            stateLock.unlock()
            continuation.resume(returning: false)
            return
        }
        let slot = slots[trackIndex]
        if ingestFailure != nil {
            stateLock.unlock()
            continuation.resume(returning: false)
            return
        }
        if chunkIndex < slot.chunks.count, slot.chunks[chunkIndex] != nil {
            stateLock.unlock()
            continuation.resume(returning: true)
            return
        }
        if slot.isEOFConfirmed && chunkIndex >= slot.chunks.count {
            stateLock.unlock()
            continuation.resume(returning: false)
            return
        }
        chunkWaiters.append(
            ChunkWaiter(
                id: id,
                trackIndex: trackIndex,
                chunkIndex: chunkIndex,
                continuation: continuation
            )
        )
        stateLock.unlock()
    }

    private func cancelWaiter(id: UUID) {
        stateLock.lock()
        if let idx = chunkWaiters.firstIndex(where: { $0.id == id }) {
            let waiter = chunkWaiters.remove(at: idx)
            stateLock.unlock()
            waiter.continuation.resume(returning: false)
        } else {
            stateLock.unlock()
        }
    }

    // MARK: - Single-Laser Ingester Loop

    private func startIngestTaskIfNeeded(initialTrackIndex: Int, initialChunkIndex: Int) {
        stateLock.lock()
        guard !isIngestRunning, ingestFailure == nil else { stateLock.unlock(); return }
        let generation = sessionGeneration
        isIngestRunning = true
        stateLock.unlock()

        ingestQueue.async { [weak self] in
            self?.runSingleLaserIngestLoop(
                generation: generation,
                startTrackIndex: initialTrackIndex,
                startChunkIndex: initialChunkIndex
            )
        }
    }

    private func runSingleLaserIngestLoop(
        generation: UInt64,
        startTrackIndex: Int,
        startChunkIndex: Int
    ) {
        OpticalIngestAccess.begin()
        defer { OpticalIngestAccess.end() }
        var cursorTrack = startTrackIndex
        var cursorChunk = startChunkIndex
        var loopStartTime = CFAbsoluteTimeGetCurrent()
        var lastTelemetryTime = loopStartTime
        var rollingSamples: [RollingReadSample] = []
        var previousMode: OpticalEngineMode?
        var lastHeartbeat = loopStartTime
        var lastHeartbeatRAM: Int64 = 0

        // One worker-owned duplicate pins the open device across concurrent teardown.
        // It is closed on every exit before another session can run on ingestQueue.
        var activeRawFD: Int32 = -1
        defer { if activeRawFD >= 0 { Darwin.close(activeRawFD) } }

        while true {
            stateLock.lock()
            guard sessionGeneration == generation, !slots.isEmpty else {
                stateLock.unlock()
                return
            }

            let activeMode = self.mode
            if previousMode != activeMode {
                rollingSamples.removeAll(keepingCapacity: true)
                loopStartTime = CFAbsoluteTimeGetCurrent()
                lastHeartbeat = loopStartTime
                lastHeartbeatRAM = ramBytesAllocated
                currentBytesPerSecond = 0
                previousMode = activeMode
            }

            // 1. Check if playback requested an immediate out-of-order jump
            if let jump = pendingJumpTarget {
                pendingJumpTarget = nil
                cursorTrack = jump.trackIndex
                cursorChunk = jump.chunkIndex
            }

            // 2. Find the next uncached (trackIndex, chunkIndex) starting from (cursorTrack, cursorChunk)
            guard let nextTarget = findNextUncachedChunkLocked(fromTrack: cursorTrack, fromChunk: cursorChunk) else {
                // 100% of all tracks on the disc are now cached in Unified Memory!
                // Close both the cddafs track FD and the raw /dev/rdiskX FD so the optical drive drops to 0 RPM (0 dB).
                openDecoder?.close()
                openDecoder = nil
                openTrackIndex = nil
                if rawDeviceFD >= 0 {
                    Darwin.close(rawDeviceFD)
                    rawDeviceFD = -1
                    #if DEBUG
                    print("[CDRAMCacheManager] 100% RAM cache complete — closed raw /dev/rdiskX descriptor for 0 RPM spin-down.")
                    #endif
                }
                if activeRawFD >= 0 { Darwin.close(activeRawFD); activeRawFD = -1 }
                isIngestRunning = false
                isCachingComplete = true
                isDriveSpunDown = true
                currentBytesPerSecond = 0.0
                let remainingWaiters = chunkWaiters
                chunkWaiters.removeAll()
                stateLock.unlock()

                for w in remainingWaiters {
                    w.continuation.resume(returning: false)
                }
                emitTelemetry()
                return
            }

            cursorTrack = nextTarget.trackIndex
            cursorChunk = nextTarget.chunkIndex
            stateLock.unlock()
            applyPendingHardwareSpeed(generation: generation, next: nextTarget)
            stateLock.lock()
            guard sessionGeneration == generation else { stateLock.unlock(); return }
            let targetSlot = slots[cursorTrack]
            let targetTrackURL = targetSlot.fileURL
            let targetTrackNumber = targetSlot.trackNumber
            let targetTrackSectorCount = targetSlot.sectorCount
            var peakTotalFrames = targetSlot.totalFrames
            if activeRawFD < 0 && rawDeviceFD >= 0 {
                activeRawFD = Darwin.dup(rawDeviceFD)
                guard activeRawFD >= 0 else {
                    stateLock.unlock()
                    failIngestion(generation: generation, message: "Unable to retain raw CD device descriptor.")
                    return
                }
            }
            let hardwarePaced = hardwareSpeedResult.ioctlReturnCode == 0
                && hardwareSpeedResult.reportedSpeedKBps > 0
                && hardwareSpeedResult.reportedSpeedKBps <= 1764
            let targetTrackHardwareLBA = iokitTrackLBAs[targetTrackNumber]

            // Determine how many consecutive uncached chunks we can read in one syscall:
            // - .hiFi: 1 chunk (25 sectors = 58,800 bytes) for fine-grained quiet pacing
            // Raw USB transfers always stay below 64 KB; cddafs VFS reads may use larger bursts.
            let usesRawIO = activeRawFD >= 0 && targetTrackHardwareLBA != nil && targetTrackSectorCount > 0
            let maxBurstChunks = usesRawIO ? 1 : ((activeMode == .ultraHiFi) ? 8 : 1)
            var burstChunkCount = 1
            while burstChunkCount < maxBurstChunks,
                  (cursorChunk + burstChunkCount) < targetSlot.chunks.count,
                  targetSlot.chunks[cursorChunk + burstChunkCount] == nil,
                  pendingJumpTarget == nil {
                burstChunkCount += 1
            }

            let currentOpenIdx = openTrackIndex
            var decoder = openDecoder
            stateLock.unlock()

            let chunkStepStartTime = CFAbsoluteTimeGetCurrent()
            let startFrame = Int64(cursorChunk * Self.chunkFrames)
            let framesToRequest = burstChunkCount * Self.chunkFrames
            var readResult: (data: Data, framesRead: Int)?
            var readPath = "RAW_IOCTL"

            // 3A. Fast Path: If direct `/dev/rdiskX` access (`rawDeviceFD`) is open and we have the track's IOKit LBA,
            // read raw 2352-byte Red Book CD-DA sectors directly via `DKIOCCDREAD` (bypassing `cddafs` VFS overhead).
            if activeRawFD >= 0,
               let baseLBA = targetTrackHardwareLBA,
               targetTrackSectorCount > 0 {
                // Close any lingering cddafs track decoder so only 1 descriptor (`rawDeviceFD`) accesses the laser
                if decoder != nil {
                    stateLock.lock()
                    openDecoder?.close()
                    openDecoder = nil
                    openTrackIndex = nil
                    stateLock.unlock()
                    decoder = nil
                }

                let chunkSectorOffset = cursorChunk * Self.sectorsPerChunk
                let remainingTrackSectors = max(0, targetTrackSectorCount - chunkSectorOffset)
                let sectorsToRead = min(burstChunkCount * Self.sectorsPerChunk, remainingTrackSectors)
                if sectorsToRead > 0 {
                    // `activeRawFD` already pins this device across a concurrent purge/descriptor close.
                    let ioStart = ProcessInfo.processInfo.systemUptime
                    readResult = OpticalHardwareControl.readRawCDDASectors(
                        rawFD: activeRawFD,
                        startSector: baseLBA + chunkSectorOffset,
                        sectorCount: sectorsToRead
                    )
                    let ioSeconds = ProcessInfo.processInfo.systemUptime - ioStart
                    stateLock.withLock {
                        if sessionGeneration == generation {
                            let oldCeiling = speedPolicy.ceiling
                            speedPolicy.record(duration: ioSeconds, mode: activeMode, appliedSpeed: hardwareSpeedResult.requestedSpeedKBps)
                            #if DEBUG
                            if speedPolicy.ceiling != oldCeiling {
                                print("[IngestTelemetry] Ultra Hi-Fi stall downshift: ceiling \(oldCeiling) -> \(speedPolicy.ceiling) KB/s")
                            }
                            #else
                            _ = oldCeiling
                            #endif
                        }
                    }
                    #if DEBUG
                    if ioSeconds > 1.0 {
                        print(String(format: "[IngestTelemetry] Slow RAW_IOCTL | LBA: %d | Sectors: %d | Duration: %.3fs", baseLBA + chunkSectorOffset, sectorsToRead, ioSeconds))
                    }
                    #endif
                }
            }

            // Once raw access is selected, never open the mounted track on a raw read failure.
            if activeRawFD >= 0 && readResult == nil {
                failIngestion(generation: generation, message: "Raw CD audio read failed. Playback stopped; no filesystem fallback attempted.")
                return
            }

            // 3B. Fallback Path: Read via `CDPCMStreamDecoder` (`F_NOCACHE = 1`, `F_RDAHEAD = 0`)
            if readResult == nil {
                readPath = "CDDAFS_PREAD"
                if currentOpenIdx != cursorTrack || decoder == nil {
                    decoder?.close()
                    decoder = nil

                    guard let newDecoder = try? CDPCMStreamDecoder(url: targetTrackURL) else {
                        failIngestion(generation: generation, message: "Unable to open CD PCM data.")
                        return
                    }

                    stateLock.lock()
                    guard sessionGeneration == generation else {
                        stateLock.unlock()
                        newDecoder.close()
                        return
                    }
                    openTrackIndex = cursorTrack
                    openDecoder = newDecoder
                    slots[cursorTrack].reconcileTotalFrames(newDecoder.totalFrames, sampleRate: newDecoder.sampleRate)
                    peakTotalFrames = newDecoder.totalFrames
                    decoder = newDecoder
                    stateLock.unlock()
                }

                if let activeDecoder = decoder {
                    readResult = try? activeDecoder.readRawInt16LEStereoData(
                        startFrame: startFrame,
                        frameCount: framesToRequest
                    )
                }
            }

            guard let result = readResult, result.framesRead > 0 else {
                failIngestion(generation: generation, message: "CD PCM read failed or ended unexpectedly.")
                return
            }
            let readCompleted = CFAbsoluteTimeGetCurrent()

            // Pre-slice chunk data outside `stateLock` to minimize lock hold duration
            let rawData = result.data
            let bytesPerChunk = Self.chunkFrames * 4
            let subChunksRead = max(1, (rawData.count + bytesPerChunk - 1) / bytesPerChunk)
            var preparedSlices: [Data] = []
            if subChunksRead == 1 {
                preparedSlices = [rawData]
            } else {
                preparedSlices.reserveCapacity(subChunksRead)
                for offsetIdx in 0..<subChunksRead {
                    let byteStart = offsetIdx * bytesPerChunk
                    let byteEnd = min(rawData.count, byteStart + bytesPerChunk)
                    if byteStart < byteEnd {
                        preparedSlices.append(Data(rawData[byteStart..<byteEnd]))
                    }
                }
            }

            // Analyze samples outside the cache lock; publish only compact bucket maxima.
            let preparedPeaks = preparedSlices.enumerated().map { offset, slice in
                var peaks = [Float](repeating: 0, count: WaveformPeakAnalyzer.defaultBucketCount)
                WaveformPeakAnalyzer.accumulate(
                    into: &peaks, chunkData: slice,
                    startFrame: Int64((cursorChunk + offset) * Self.chunkFrames),
                    totalFrames: peakTotalFrames)
                return peaks
            }

            stateLock.lock()
            guard sessionGeneration == generation, cursorTrack < slots.count else {
                stateLock.unlock()
                return
            }

            sessionBytes += Int64(rawData.count)
            sessionReadSeconds += max(0, readCompleted - chunkStepStartTime)
            let slot = slots[cursorTrack]
            var bytesReadThisStep: Int64 = 0
            var readyWaiters: [(CheckedContinuation<Bool, Never>, Bool)] = []

            for (offsetIdx, slice) in preparedSlices.enumerated() {
                let cIdx = cursorChunk + offsetIdx
                guard cIdx < slot.chunks.count else { break }

                if slot.chunks[cIdx] == nil {
                    slot.chunks[cIdx] = slice
                    slot.cachedChunkCount += 1
                    ramBytesAllocated += Int64(slice.count)
                    bytesReadThisStep += Int64(slice.count)
                    for bucket in slot.peaks.indices {
                        slot.peaks[bucket] = max(slot.peaks[bucket], preparedPeaks[offsetIdx][bucket])
                    }
                    slot.peaksRevision &+= 1
                }

                // Collect any playback continuations waiting for (cursorTrack, cIdx)
                var i = 0
                while i < chunkWaiters.count {
                    if chunkWaiters[i].trackIndex == cursorTrack && chunkWaiters[i].chunkIndex == cIdx {
                        let w = chunkWaiters.remove(at: i)
                        readyWaiters.append((w.continuation, true))
                    } else {
                        i += 1
                    }
                }
            }

            // If we got fewer frames than requested, we hit the true end of this track
            if result.framesRead < framesToRequest {
                let trueTotalFrames = startFrame + Int64(result.framesRead)
                slot.reconcileTotalFrames(trueTotalFrames, sampleRate: slot.sampleRate)
            }

            if slot.isFullyCached {
                cachedTrackIDs.insert(slot.trackNumber)
                WaveformPeakAnalyzer.shared.storePeaks(slot.peaks, for: slot.fileURL)
            }

            cursorChunk += subChunksRead
            if cursorChunk >= slot.chunks.count {
                cursorTrack = (cursorTrack + 1) % slots.count
                cursorChunk = 0
            }

            // Check how much cushion the current playhead has (for .hiFi initial 3-second cushion vs quiet pacing)
            let playhead = activePlayhead
            var playheadCushionChunks = 0
            if playhead.trackIndex < slots.count {
                let pSlot = slots[playhead.trackIndex]
                var checkIdx = playhead.chunkIndex
                while checkIdx < pSlot.chunks.count, pSlot.chunks[checkIdx] != nil, playheadCushionChunks < 12 {
                    playheadCushionChunks += 1
                    checkIdx += 1
                }
                if checkIdx >= pSlot.chunks.count {
                    playheadCushionChunks = 12
                }
            }
            let hasPendingJump = (pendingJumpTarget != nil)
            stateLock.unlock()

            // Resume any playback continuations immediately outside the lock
            for (continuation, hasData) in readyWaiters {
                continuation.resume(returning: hasData)
            }

            // 4. Per-Chunk Software Token-Bucket Pacing in .hiFi Mode (~8.0x = 1,411,200 bytes/sec)
            // Zero credit accumulation across chunks: if a chunk read is faster than 8.0x (~41.67 ms per 58,800 B chunk)
            // once the 3-second (9-chunk) playhead cushion is ready, sleep the exact remainder of that chunk's budget.
            var pacingSeconds = 0.0
            if activeMode == .hiFi && !(readPath == "RAW_IOCTL" && hardwarePaced) && !hasPendingJump && playheadCushionChunks >= 9 && bytesReadThisStep > 0 {
                let targetBps = Self.hiFiTargetSpeedMultiplier * Self.redBook1xBytesPerSecond
                let expectedStepDuration = Double(bytesReadThisStep) / targetBps
                let elapsedStepDuration = CFAbsoluteTimeGetCurrent() - chunkStepStartTime
                let sleepNeeded = expectedStepDuration - elapsedStepDuration
                if sleepNeeded > 0.002 {
                    pacingSeconds = sleepNeeded
                    wakeCondition.lock()
                    _ = wakeCondition.wait(until: Date(timeIntervalSinceNow: sleepNeeded))
                    wakeCondition.unlock()
                }
            }

            // 5. True Physical Throughput Calculation (Strict 1.0-Second Rolling Wall-Clock Window)
            // No target smoothing, no EMA blending:
            // currentReadSpeedMultiplier = (uncachedBytesReadInLast1Second / wallClockWindowSeconds) / 176,400.0
            let now = CFAbsoluteTimeGetCurrent()
            if bytesReadThisStep > 0 {
                rollingSamples.append(RollingReadSample(timestamp: readCompleted, bytes: bytesReadThisStep))
            }
            let windowCutoff = now - 1.0
            while let first = rollingSamples.first, first.timestamp < windowCutoff {
                rollingSamples.removeFirst()
            }

            let bytesInWindow = rollingSamples.reduce(Int64(0)) { $0 + $1.bytes }
            let wallClockSecondsElapsed = min(1.0, max(0.15, now - loopStartTime))
            let measuredMultiplier = (Double(bytesInWindow) / wallClockSecondsElapsed) / Self.redBook1xBytesPerSecond

            #if DEBUG
            var debugLogLine: String?
            #endif
            stateLock.lock()
            if sessionGeneration == generation && !isCachingComplete {
                currentBytesPerSecond = max(0.0, measuredMultiplier * Self.redBook1xBytesPerSecond)
            }
            if sessionGeneration == generation && now - lastHeartbeat >= 1 {
                #if DEBUG
                let delta = ramBytesAllocated - lastHeartbeatRAM
                let cached = slots.reduce(0) { $0 + $1.cachedChunkCount }
                let total = slots.reduce(0) { $0 + $1.chunks.count }
                debugLogLine = String(format: "[IngestTelemetry] Path: %@ | Instant: %.1fx (%.2f MB/s) | DeltaRAM: +%.2f MB | Progress: %.1f%% | Interval: %.3fs | LastIO: %.3fs | PaceRequested: %.3fs",
                             readPath, currentBytesPerSecond / Self.redBook1xBytesPerSecond,
                             currentBytesPerSecond / 1_000_000, Double(delta) / 1_000_000,
                             Double(cached) / Double(max(1, total)) * 100, now - lastHeartbeat, readCompleted - chunkStepStartTime, pacingSeconds)
                #else
                _ = lastHeartbeatRAM
                _ = pacingSeconds
                #endif
                lastHeartbeat = now
                lastHeartbeatRAM = ramBytesAllocated
            }
            stateLock.unlock()

            #if DEBUG
            if let debugLogLine {
                print(debugLogLine)
            }
            #endif

            if (now - lastTelemetryTime) >= 0.20 {
                lastTelemetryTime = now
                emitTelemetry()
            }
        }
    }

    /// Finds the next `(trackIndex, chunkIndex)` that has `chunks[chunkIndex] == nil`,
    /// searching forward from `(fromTrack, fromChunk)` to the end of the disc and wrapping around.
    private func findNextUncachedChunkLocked(fromTrack: Int, fromChunk: Int) -> (trackIndex: Int, chunkIndex: Int)? {
        guard !slots.isEmpty else { return nil }
        let trackCount = slots.count
        let startTrack = max(0, min(trackCount - 1, fromTrack))

        let firstSlot = slots[startTrack]
        if !firstSlot.isFullyCached {
            let safeStartChunk = max(0, min(firstSlot.chunks.count, fromChunk))
            for c in safeStartChunk..<firstSlot.chunks.count where firstSlot.chunks[c] == nil {
                return (startTrack, c)
            }
        }

        for offset in 1...trackCount {
            let tIdx = (startTrack + offset) % trackCount
            let slot = slots[tIdx]
            guard !slot.isFullyCached else { continue }
            for c in 0..<slot.chunks.count where slot.chunks[c] == nil {
                return (tIdx, c)
            }
        }

        return nil
    }

    // MARK: - Telemetry Emission

    private func emitTelemetry() {
        stateLock.lock()
        var totalChunks = 0
        var cachedChunks = 0
        for slot in slots {
            totalChunks += slot.chunks.count
            cachedChunks += slot.cachedChunkCount
        }
        let progress: Double
        if isCachingComplete {
            progress = 1.0
        } else if totalChunks > 0 {
            progress = min(1.0, max(0.0, Double(cachedChunks) / Double(totalChunks)))
        } else {
            progress = 0.0
        }

        let snapshot = CDRAMCacheTelemetry(
            ramCacheProgress: progress,
            cachedTrackIDs: cachedTrackIDs,
            reportedHardwareSpeedKBps: hardwareSpeedResult.reportedSpeedKBps,
            currentBytesPerSecond: currentBytesPerSecond,
            totalDiscMBReadThisSession: Double(sessionBytes) / 1_000_000,
            averageSessionSpeedX: sessionReadSeconds > 0 ? Double(sessionBytes) / sessionReadSeconds / Self.redBook1xBytesPerSecond : 0,
            ramBytesAllocated: ramBytesAllocated,
            isDriveSpunDown: isDriveSpunDown,
            isCachingComplete: isCachingComplete,
            hardwareSpeedControlStatus: hardwareSpeedResult.statusDescription,
            needsHardwareAuthorization: hardwareSpeedResult.needsAuthorization
        )
        stateLock.unlock()

        onTelemetryUpdate(snapshot)
    }
}

/// Session-local policy; operates on completed raw chunks, not playback time.
/// A downshift is sticky for this disc session, preventing repeated up/down oscillation.
struct UltraHiFiSpeedPolicy {
    private(set) var completedChunks = 0
    private(set) var mediumChunks = 0
    private(set) var ceiling: UInt16 = 65535
    private var recentSlow: [Bool] = []

    func target(lba: Int) -> UInt16 {
        let ramp: UInt16 = lba < 1500 || completedChunks < 30 ? 1764 : (mediumChunks < 30 ? 2822 : 65535)
        return min(ramp, ceiling)
    }

    mutating func record(duration: Double, mode: OpticalEngineMode, appliedSpeed: UInt16) {
        let first = completedChunks == 0
        completedChunks += 1
        guard mode == .ultraHiFi else { recentSlow.removeAll(); return }
        if appliedSpeed == 2822 { mediumChunks += 1 }
        recentSlow.append(!first && duration > 1)
        if recentSlow.count > 20 { recentSlow.removeFirst() }
        if recentSlow.filter({ $0 }).count >= 2 {
            ceiling = min(ceiling, appliedSpeed > 2822 ? 2822 : 1764)
            recentSlow.removeAll()
        }
    }
}
