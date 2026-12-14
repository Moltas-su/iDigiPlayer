import Accelerate
import Darwin
import Foundation
import AVFoundation

/// Pure geometry and coordinate mapping functions for the vertical waveform scrubber.
public enum VerticalScrubberGeometry {
    /// Maps a Y coordinate within a given track height (running top-to-bottom: 0 = top, trackHeight = bottom)
    /// to a clamped playback time in seconds within [0, duration].
    public static func time(forY y: CGFloat, trackHeight: CGFloat, duration: TimeInterval) -> TimeInterval {
        guard trackHeight > 0, duration > 0, !duration.isNaN, !duration.isInfinite else { return 0.0 }
        let fraction = max(0.0, min(1.0, Double(y / trackHeight)))
        return fraction * duration
    }

    /// Maps a playback time in seconds to a clamped Y coordinate within [0, trackHeight].
    public static func yPosition(forTime time: TimeInterval, duration: TimeInterval, trackHeight: CGFloat) -> CGFloat {
        guard duration > 0, trackHeight > 0, !duration.isNaN, !duration.isInfinite else { return 0.0 }
        let fraction = max(0.0, min(1.0, time / duration))
        return CGFloat(fraction) * trackHeight
    }
}

/// Computes, caches, and accumulates downsampled audio peak envelopes for vertical waveform visualization.
///
/// Ensures compliance with optical drive constraints:
/// - Never invokes blocking `AVAudioFile` on `/Volumes/Audio CD/*.aiff` files.
/// - Downsamples directly from 16-bit PCM chunks as cached by `CDRAMCacheManager`.
/// - Asynchronously decodes non-cached tracks using `CDPCMStreamDecoder` (POSIX `pread` with `F_NOCACHE`).
/// - Keeps track waveform envelope points cached in memory for instantaneous track switching.
public final class WaveformPeakAnalyzer: @unchecked Sendable {
    public static let defaultBucketCount: Int = 240
    public static let shared = WaveformPeakAnalyzer()

    private let lock = NSLock()
    private var cache: [URL: [Float]] = [:]

    public init() {}

    /// Retrieves cached peak envelope for a track URL if already computed.
    public func cachedPeaks(for url: URL) -> [Float]? {
        lock.lock()
        defer { lock.unlock() }
        return cache[url]
    }

    /// Stores peak envelope points in memory for a track URL.
    public func storePeaks(_ peaks: [Float], for url: URL) {
        lock.lock()
        defer { lock.unlock() }
        cache[url] = peaks
    }

    /// Clears the in-memory peak envelope cache.
    public func clearCache() {
        lock.lock()
        defer { lock.unlock() }
        cache.removeAll()
    }

    /// Downsamples a Float sample array into `bucketCount` normalized peak amplitude buckets in `0.0 ... 1.0`.
    public static func downsample(samples: [Float], bucketCount: Int = defaultBucketCount) -> [Float] {
        guard bucketCount > 0 else { return [] }
        guard !samples.isEmpty else {
            return Array(repeating: 0.0, count: bucketCount)
        }
        var buckets = [Float](repeating: 0.0, count: bucketCount)
        let total = samples.count

        for b in 0..<bucketCount {
            let start = (b * total) / bucketCount
            let end = max(start + 1, ((b + 1) * total) / bucketCount)
            var peak: Float = 0.0
            for i in start..<min(end, total) {
                let mag = abs(samples[i])
                if mag > peak { peak = mag }
            }
            buckets[b] = min(1.0, peak)
        }
        return buckets
    }

    /// Normalizes a peak envelope array so the highest peak scales to `targetPeak`.
    /// Preserves silent signals if the peak is near zero.
    public static func normalizePeaks(_ peaks: [Float], targetPeak: Float = 1.0) -> [Float] {
        guard !peaks.isEmpty else { return [] }
        var maxAmp: Float = 0.0
        for p in peaks {
            let a = abs(p)
            if a > maxAmp { maxAmp = a }
        }
        guard maxAmp > 0.0001 else { return peaks }
        let scale = targetPeak / maxAmp
        return peaks.map { max(0.0, min(1.0, $0 * scale)) }
    }

    /// Downsamples 16-bit signed little-endian stereo PCM bytes into `bucketCount` normalized peak amplitude buckets in `0.0 ... 1.0`.
    public static func downsample(int16Data: Data, totalFrames: Int64, bucketCount: Int = defaultBucketCount) -> [Float] {
        guard bucketCount > 0 else { return [] }
        guard !int16Data.isEmpty, totalFrames > 0 else {
            return Array(repeating: 0.0, count: bucketCount)
        }
        var buckets = [Float](repeating: 0.0, count: bucketCount)
        accumulate(
            into: &buckets,
            chunkData: int16Data,
            startFrame: 0,
            totalFrames: totalFrames,
            bucketCount: bucketCount
        )
        return buckets
    }

    /// Progressively accumulates 16-bit signed little-endian stereo PCM chunk data into an existing bucket array.
    /// Steps by contiguous bucket frame ranges so integer division and Float scaling occur once per bucket
    /// rather than on every individual stereo sample frame.
    public static func accumulate(
        into buckets: inout [Float],
        chunkData: Data,
        startFrame: Int64,
        totalFrames: Int64,
        bucketCount: Int = defaultBucketCount
    ) {
        guard bucketCount > 0, totalFrames > 0, !chunkData.isEmpty else { return }
        if buckets.count != bucketCount {
            buckets = Array(repeating: 0.0, count: bucketCount)
        }

        let framesInChunk = chunkData.count / 4
        guard framesInChunk > 0 else { return }
        let bucketCount64 = Int64(bucketCount)
        let scale: Float = 1.0 / 32768.0

        chunkData.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: Int16.self).baseAddress else { return }
            // Exact vector conversion/reduction preserves even single-sample transients.
            var samples = [Float](repeating: 0, count: framesInChunk * 2)
            vDSP_vflt16(ptr, 1, &samples, 1, vDSP_Length(samples.count))
            var f = 0
            while f < framesInChunk {
                let currentFrame = max(0, startFrame + Int64(f))
                let b = min(bucketCount - 1, max(0, Int((currentFrame * bucketCount64) / totalFrames)))

                // Compute the contiguous range of frames [f ..< fEnd] that map to bucket `b`
                let fEnd: Int
                if b >= bucketCount - 1 {
                    fEnd = framesInChunk
                } else {
                    let nextBucketStartFrame = ((Int64(b + 1) * totalFrames) + bucketCount64 - 1) / bucketCount64
                    let remainingInBucket = Int(max(1, nextBucketStartFrame - (startFrame + Int64(f))))
                    fEnd = min(framesInChunk, f + remainingInBucket)
                }

                var peak: Float = 0
                samples.withUnsafeBufferPointer { buffer in
                    vDSP_maxmgv(buffer.baseAddress!.advanced(by: f * 2), 1, &peak, vDSP_Length((fEnd - f) * 2))
                }
                let normalized = min(1.0, peak * scale)
                if normalized > buckets[b] {
                    buckets[b] = normalized
                }
                f = fEnd
            }
        }
    }

    /// Asynchronously computes or retrieves downsampled peaks for an AudioCDTrack without blocking the main thread.
    /// Uses `CDPCMStreamDecoder` (POSIX `pread` with `F_NOCACHE`) when decoding from disk.
    /// Fail closed: a waveform scan must never open an optical track or an unknown filesystem.
    static func allowsBackgroundScan(for url: URL) -> Bool {
        guard url.isFileURL else { return false }
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return false }
        let type = withUnsafePointer(to: &info.f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
        }
        return type != "cddafs"
    }

    public func loadPeaksAsynchronously(for track: AudioCDTrack) async -> [Float] {
        if let cached = cachedPeaks(for: track.fileURL) {
            return cached
        }

        let worker = Task.detached(priority: .utility) { [weak self] () -> [Float] in
            guard !Task.isCancelled, Self.allowsBackgroundScan(for: track.fileURL),
                  let decoder = try? CDPCMStreamDecoder(url: track.fileURL) else {
                return Array(repeating: 0.0, count: Self.defaultBucketCount)
            }
            defer { decoder.close() }

            let total = decoder.totalFrames
            guard total > 0 else {
                return Array(repeating: 0.0, count: Self.defaultBucketCount)
            }

            var buckets = [Float](repeating: 0.0, count: Self.defaultBucketCount)
            let chunkSize = 44_100 * 4 // Read in 4-second (~705 KB) chunks to minimize syscalls
            var currentFrame: Int64 = 0

            while currentFrame < total {
                if Task.isCancelled { break }
                let framesToRead = min(chunkSize, Int(total - currentFrame))
                guard let result = try? decoder.readRawInt16LEStereoData(startFrame: currentFrame, frameCount: framesToRead),
                      result.framesRead > 0 else {
                    break
                }
                Self.accumulate(
                    into: &buckets,
                    chunkData: result.data,
                    startFrame: currentFrame,
                    totalFrames: total,
                    bucketCount: Self.defaultBucketCount
                )
                currentFrame += Int64(result.framesRead)
            }

            if !Task.isCancelled && currentFrame >= total {
                self?.storePeaks(buckets, for: track.fileURL)
            }
            return buckets
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}
