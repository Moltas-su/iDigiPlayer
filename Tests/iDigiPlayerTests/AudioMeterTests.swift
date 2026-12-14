import Testing
import AVFoundation
import AppKit
import ImageIO
import UniformTypeIdentifiers
@testable import iDigiPlayer

@Suite("Vertical waveform scrubber and hi-fi controls")
struct AudioMeterTests {
    private func scopeBuffer(frames: Int, offset: Int = 0) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let channels = try #require(buffer.floatChannelData)
        for i in 0..<frames {
            channels[0][i] = Float(i + offset) / 44_100
            channels[1][i] = -channels[0][i]
        }
        return buffer
    }

    @Test func visualizerAdvancesBetweenBatchedAudioCallbacks() throws {
        let mailbox = VisualizerSamples()
        mailbox.capture(try scopeBuffer(frames: 4410), at: 0)
        // One 100ms tap callback must supply distinct, time-correct 60Hz frames.
        let first = mailbox.snapshot(at: 0.05)
        let next = mailbox.snapshot(at: 0.05 + 1.0 / 60)
        #expect(first.count == 512)
        #expect(abs(first[0] - 0.01) < 0.00001)
        #expect(abs(first[511] - 0.05) < 0.00001)
        for i in first.indices {
            #expect(abs(next[i] - first[i] - Float(1.0 / 60)) < 0.00001)
        }
        mailbox.reset()
        #expect(mailbox.snapshot(at: 0.06).allSatisfy { $0 == 0 })
        #expect(abs(first[511] - 0.05) < 0.00001)
    }

    @Test func visualizerIgnoresTapBatchBoundariesAndHandlesWrap() throws {
        let single = VisualizerSamples()
        let batched = VisualizerSamples()
        single.capture(try scopeBuffer(frames: 40_000), at: 0)
        for offset in stride(from: 0, to: 40_000, by: 1000) {
            batched.capture(try scopeBuffer(frames: 1000, offset: offset), at: Double(offset) / 44_100)
        }
        let expected = single.snapshot(at: 0.85)
        let actual = batched.snapshot(at: 0.85)
        for i in expected.indices { #expect(abs(expected[i] - actual[i]) < 0.00001) }
        #expect(abs(actual[511] - 0.85) < 0.00001)
        #expect(batched.snapshot(at: 2).allSatisfy { $0 == 0 })
    }

    @Test func visualizerDiscontinuityDoesNotJoinUnrelatedAudio() throws {
        let mailbox = VisualizerSamples()
        mailbox.capture(try scopeBuffer(frames: 4410), at: 0)
        mailbox.capture(try scopeBuffer(frames: 441, offset: 4410), at: 1)
        let result = mailbox.snapshot(at: 1.009)
        #expect(result.prefix(300).allSatisfy { $0 == 0 })
        #expect(abs(result[511] - 0.109) < 0.00001)
        #expect(mailbox.snapshot(at: .nan).isEmpty)
    }

    @Test(arguments: [60, 120])
    func visualizerLiveTapDeliveryAdvancesDespiteHostTimeJitter(refreshRate: Int) throws {
        let mailbox = VisualizerSamples()
        let framesPerBatch = refreshRate / 10
        var previous: Float?
        // The callback arrives 100 ms AFTER its first-frame timestamp. Deliver
        // batches only as wall time reaches them, unlike preloaded-history tests.
        for frame in 0..<(refreshRate * 2) {
            let batch = frame / framesPerBatch
            let delivery = 0.1 + Double(batch) * 0.1
            if frame % framesPerBatch == 0 {
                let jitter = batch == 0 ? 0 : (batch.isMultiple(of: 2) ? -0.001 : 0.001)
                mailbox.captureLive(try scopeBuffer(frames: 4410, offset: batch * 4410),
                    firstFrameTime: delivery - 0.1 + jitter, deliveryTime: delivery)
            }
            let now = 0.104 + Double(frame) / Double(refreshRate)
            let snapshot = mailbox.snapshot(at: now)
            let latest = try #require(snapshot.last)
            #expect(abs(latest - Float(now - 0.1)) < 0.00001)
            if let previous {
                #expect(latest > previous)
                #expect(abs(latest - previous - Float(1.0 / Double(refreshRate))) < 0.00001)
            }
            // Check the entire window after warmup, including samples retained
            // from the preceding batch: resetting on jitter would zero these.
            if now >= 0.14 {
                for i in snapshot.indices {
                    let expected = now - 0.1 - 0.04 + Double(i) * 0.04 / 511
                    #expect(abs(snapshot[i] - Float(expected)) < 0.00001)
                }
            }
            previous = latest
        }
    }

    @Test func visualizerLiveTapWithoutHostTimeUsesDeliveryClock() throws {
        let mailbox = VisualizerSamples()
        mailbox.captureLive(try scopeBuffer(frames: 4410), firstFrameTime: nil, deliveryTime: 10)
        let first = mailbox.snapshot(at: 10.05)
        let next = mailbox.snapshot(at: 10.05 + 1.0 / 60)
        #expect(abs(first[511] - 0.05) < 0.00001)
        #expect(abs(next[511] - first[511] - Float(1.0 / 60)) < 0.00001)
    }

    @Test func visualizerLatencyAdjustmentSelectsEarlierOrLaterAudio() throws {
        let mailbox = VisualizerSamples()
        mailbox.capture(try scopeBuffer(frames: 4410), at: 0)
        let delayed = mailbox.snapshot(at: 0.08, latencyMilliseconds: 20)
        let advanced = mailbox.snapshot(at: 0.06, latencyMilliseconds: -20)
        #expect(abs(delayed[511] - 0.06) < 0.00001)
        #expect(abs(advanced[511] - 0.08) < 0.00001)
        #expect(VisualizerTiming.adjustedTime(1, latencyMilliseconds: .nan) == 1)
        #expect(VisualizerTiming.adjustedTime(1, latencyMilliseconds: 999) == 0.75)
        #expect(VisualizerTiming.adjustedTime(1, latencyMilliseconds: -999) == 1.1)
    }

    @Test func visualizerDelayedWindowSurvivesExpandedHistoryWrap() throws {
        let mailbox = VisualizerSamples()
        mailbox.capture(try scopeBuffer(frames: 150_000), at: 0)
        let snapshot = mailbox.snapshot(at: 3.3, windowSeconds: 0.25, latencyMilliseconds: 250)
        #expect(abs(snapshot[0] - 2.8) < 0.00001)
        #expect(abs(snapshot[511] - 3.05) < 0.00001)
    }

    @Test func visualizerArtworkProcessorExtractsDistinctAlbumColorsAndMonochromeFallback() throws {
        let width = 60
        let height = 60
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("Failed to allocate test CGContext")
            return
        }
        // Paint distinct red, blue, and yellow bands like a colorful album cover.
        ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.12, blue: 0.12, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 20, height: height))
        ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.35, blue: 0.88, alpha: 1))
        ctx.fill(CGRect(x: 20, y: 0, width: 20, height: height))
        ctx.setFillColor(CGColor(srgbRed: 0.92, green: 0.78, blue: 0.10, alpha: 1))
        ctx.fill(CGRect(x: 40, y: 0, width: 20, height: height))
        guard let tricolorCG = ctx.makeImage() else {
            Issue.record("Failed to build tricolor CGImage")
            return
        }

        let palette = VisualizerArtworkProcessor.extractVisualizerColors(from: tricolorCG)
        #expect(palette.count == 3)
        // All extracted colors must be luminous so the trace pops over the pitch-black background.
        for color in palette {
            #expect(max(color.red, max(color.green, color.blue)) >= 0.90)
        }

        // Monochrome / grayscale cover should fall back cleanly to crisp white.
        ctx.setFillColor(CGColor(srgbRed: 0.25, green: 0.25, blue: 0.25, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let monoCG = ctx.makeImage() else {
            Issue.record("Failed to build monochrome CGImage")
            return
        }
        let monoPalette = VisualizerArtworkProcessor.extractVisualizerColors(from: monoCG)
        #expect(monoPalette == VisualizerArtworkProcessor.defaultPalette)
    }

    @Test func visualizerSurvivesClockDriftAndLateTapDeliveryWithoutDroppingToZero() throws {
        let mailbox = VisualizerSamples()
        // Simulate 12 seconds of 100ms audio tap batches with +3 ms/batch clock drift (hitting >25 ms at ~9s)
        // and an occasional 140 ms late tap delivery, verifying the waveform never resets or zeroes out.
        var offset = 0
        for batch in 0..<120 {
            let drift = Double(batch) * 0.003
            let firstFrameTime = Double(batch) * 0.1 + drift
            let extraDelay = (batch == 75) ? 0.04 : 0.0
            mailbox.captureLive(
                try scopeBuffer(frames: 4410, offset: offset),
                firstFrameTime: firstFrameTime + extraDelay,
                deliveryTime: firstFrameTime + 0.1 + extraDelay
            )
            offset += 4410

            let queryTime = firstFrameTime + 0.12 + extraDelay
            let slice = mailbox.snapshot(at: queryTime)
            #expect(slice.count == 512)
            if batch >= 1 {
                #expect(slice.allSatisfy { $0 > 0 })
            }
        }
    }

    @Test func visualizerMaskDiscToCircleMakesCornersAndSpindleHoleTransparent() throws {
        let dim = 100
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
            Issue.record("Failed to allocate source disc CGContext")
            return
        }
        // Fill entire square with opaque light-gray flatbed scanner background + colorful disc.
        ctx.setFillColor(CGColor(srgbRed: 0.75, green: 0.75, blue: 0.75, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: dim, height: dim))
        ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.2, blue: 0.2, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 4, y: 4, width: dim - 8, height: dim - 8))
        guard let rawDisc = ctx.makeImage(),
              let masked = VisualizerArtworkProcessor.maskDiscToCircle(rawDisc, targetSize: 100),
              let dataProvider = masked.dataProvider,
              let data = dataProvider.data as Data? else {
            Issue.record("Failed to mask test disc image")
            return
        }

        let bpr = masked.bytesPerRow
        func alphaAt(x: Int, y: Int) -> UInt8 {
            data[y * bpr + x * 4 + 3]
        }

        // Top-left scanner corner must be fully transparent.
        #expect(alphaAt(x: 0, y: 0) == 0)
        // Center spindle hole must be fully transparent.
        #expect(alphaAt(x: 50, y: 50) == 0)
        // Mid-disc body must remain opaque.
        #expect(alphaAt(x: 75, y: 50) == 255)
    }

    @Test func scopeSegmentCursorMatchesReferenceAcrossBoundariesAndGaps() {
        let segments = [
            AudioPlaybackController.InFlightScopeSegment(startFrame: 0, frameCount: 4,
                sampleRate: 44_100, monoSamples: [1, 2, 3, 4]),
            AudioPlaybackController.InFlightScopeSegment(startFrame: 4, frameCount: 4,
                sampleRate: 44_100, monoSamples: [5, 6, 7, 8]),
            AudioPlaybackController.InFlightScopeSegment(startFrame: 12, frameCount: 4,
                sampleRate: 44_100, monoSamples: [9, 10, 11, 12])
        ]
        // Covers adjacent boundaries, missing buffers, endpoints, repeated sample positions,
        // and windows before/after the retained buffers.
        for start: Int64 in [0, 3, 4, 8, 11, 16, 20] {
            for span: Int64 in [2, 8, 20] {
                for count in [2, 7, 32] {
                    let expected: [Float] = (0..<count).map { i in
                        let frame = start + Int64(Double(i) / Double(count - 1) * Double(span))
                        guard let segment = segments.last(where: {
                            frame >= $0.startFrame && frame < $0.startFrame + Int64($0.frameCount)
                        }) else { return 0 }
                        return segment.monoSamples[Int(frame - segment.startFrame)]
                    }
                    #expect(AudioPlaybackController.scopeSlice(from: segments, startFrame: start,
                        windowFrames: span, pointCount: count) == expected)
                }
            }
        }
        #expect(AudioPlaybackController.scopeSlice(from: [], startFrame: 0,
            windowFrames: 10, pointCount: 4) == [0, 0, 0, 0])
        #expect(AudioPlaybackController.scopeSlice(from: segments, startFrame: 0,
            windowFrames: 10, pointCount: 1).isEmpty)
    }

    @Test func verticalScrubberTimeCoordinateMappingAndClamping() {
        let trackHeight: CGFloat = 540.0
        let duration: TimeInterval = 180.0

        // 1. time(forY:trackHeight:duration:)
        // Top edge (y = 0) -> 0.0s (start of track)
        #expect(VerticalScrubberGeometry.time(forY: 0, trackHeight: trackHeight, duration: duration) == 0.0)

        // Midpoint (y = 270) -> 90.0s (halfway through track)
        let midTime = VerticalScrubberGeometry.time(forY: 270, trackHeight: trackHeight, duration: duration)
        #expect(abs(midTime - 90.0) < 0.001)

        // Bottom edge (y = 540) -> 180.0s (end of track)
        let endTime = VerticalScrubberGeometry.time(forY: 540, trackHeight: trackHeight, duration: duration)
        #expect(abs(endTime - 180.0) < 0.001)

        // Out of bounds top clamping (negative y) -> clamped to 0.0
        #expect(VerticalScrubberGeometry.time(forY: -50, trackHeight: trackHeight, duration: duration) == 0.0)

        // Out of bounds bottom clamping (excessive y) -> clamped to duration
        #expect(VerticalScrubberGeometry.time(forY: 800, trackHeight: trackHeight, duration: duration) == 180.0)

        // Zero duration / height safety
        #expect(VerticalScrubberGeometry.time(forY: 100, trackHeight: 0, duration: duration) == 0.0)
        #expect(VerticalScrubberGeometry.time(forY: 100, trackHeight: trackHeight, duration: 0) == 0.0)

        // 2. yPosition(forTime:duration:trackHeight:)
        // Start time -> y = 0
        #expect(VerticalScrubberGeometry.yPosition(forTime: 0, duration: duration, trackHeight: trackHeight) == 0.0)

        // Midpoint time (90s) -> y = 270.0
        let midY = VerticalScrubberGeometry.yPosition(forTime: 90, duration: duration, trackHeight: trackHeight)
        #expect(abs(midY - 270.0) < 0.001)

        // End time (180s) -> y = 540.0
        let endY = VerticalScrubberGeometry.yPosition(forTime: 180, duration: duration, trackHeight: trackHeight)
        #expect(abs(endY - 540.0) < 0.001)

        // Negative time clamping -> y = 0
        #expect(VerticalScrubberGeometry.yPosition(forTime: -20, duration: duration, trackHeight: trackHeight) == 0.0)

        // Exceeded time clamping -> y = trackHeight
        #expect(VerticalScrubberGeometry.yPosition(forTime: 250, duration: duration, trackHeight: trackHeight) == trackHeight)

        // Zero duration / height safety
        #expect(VerticalScrubberGeometry.yPosition(forTime: 50, duration: 0, trackHeight: trackHeight) == 0.0)
        #expect(VerticalScrubberGeometry.yPosition(forTime: 50, duration: duration, trackHeight: 0) == 0.0)
    }

    @Test func verticalWaveformPeakDownsamplingAndNormalization() {
        // 1. Float downsampling
        var rawSamples = [Float](repeating: 0.1, count: 1000)
        for i in 500..<1000 {
            rawSamples[i] = 0.8
        }
        let buckets = WaveformPeakAnalyzer.downsample(samples: rawSamples, bucketCount: 10)
        #expect(buckets.count == 10)
        #expect(abs(buckets[0] - 0.1) < 0.01)
        #expect(abs(buckets[4] - 0.1) < 0.01)
        #expect(abs(buckets[5] - 0.8) < 0.01)
        #expect(abs(buckets[9] - 0.8) < 0.01)

        // Empty samples return zeros
        let emptyBuckets = WaveformPeakAnalyzer.downsample(samples: [], bucketCount: 10)
        #expect(emptyBuckets.count == 10)
        #expect(emptyBuckets.allSatisfy { $0 == 0 })

        // 2. Peak envelope normalization
        let unnormalized: [Float] = [0.1, 0.25, 0.5, 0.3, 0.05]
        let normalized = WaveformPeakAnalyzer.normalizePeaks(unnormalized, targetPeak: 1.0)
        #expect(normalized.count == unnormalized.count)
        let maxPeak = normalized.max() ?? 0
        #expect(abs(maxPeak - 1.0) < 0.001)
        #expect(abs(normalized[0] - 0.2) < 0.001) // 0.1 * (1.0 / 0.5) = 0.2

        // Normalizing silence returns zeros unchanged
        let silent = WaveformPeakAnalyzer.normalizePeaks([0, 0, 0], targetPeak: 1.0)
        #expect(silent.allSatisfy { $0 == 0 })

        // Empty input returns empty
        #expect(WaveformPeakAnalyzer.normalizePeaks([]).isEmpty)

        // 3. 16-bit PCM Int16 stereo data downsampling
        let totalFrames: Int64 = 100
        var pcmData = Data(count: Int(totalFrames) * 4)
        pcmData.withUnsafeMutableBytes { raw in
            let ptr = raw.bindMemory(to: Int16.self).baseAddress!
            for f in 0..<Int(totalFrames) {
                // Peak amplitude half-scale = 16384 (0.5 normalized)
                ptr[f * 2] = 16384
                ptr[f * 2 + 1] = 8192
            }
        }

        let pcmBuckets = WaveformPeakAnalyzer.downsample(int16Data: pcmData, totalFrames: totalFrames, bucketCount: 4)
        #expect(pcmBuckets.count == 4)
        for b in pcmBuckets {
            #expect(abs(b - 0.5) < 0.01)
        }

        // 4. Progressive chunk accumulation
        var accumBuckets = [Float](repeating: 0.0, count: 4)
        WaveformPeakAnalyzer.accumulate(
            into: &accumBuckets,
            chunkData: pcmData,
            startFrame: 0,
            totalFrames: totalFrames,
            bucketCount: 4
        )
        #expect(accumBuckets.count == 4)
        for b in accumBuckets {
            #expect(abs(b - 0.5) < 0.01)
        }
    }

    @Test func audioCDTrackDurationFormatting() {
        let trackZero = AudioCDTrack(trackNumber: 1, title: "Zero", fileURL: URL(fileURLWithPath: "/tmp/0.aiff"), duration: 0)
        #expect(trackZero.formattedDuration == "--:--")

        let track65 = AudioCDTrack(trackNumber: 2, title: "Track 2", fileURL: URL(fileURLWithPath: "/tmp/1.aiff"), duration: 65)
        #expect(track65.formattedDuration == "01:05")

        let track243 = AudioCDTrack(trackNumber: 3, title: "Track 3", fileURL: URL(fileURLWithPath: "/tmp/2.aiff"), duration: 243)
        #expect(track243.formattedDuration == "04:03")

        let track3600 = AudioCDTrack(trackNumber: 4, title: "Track 4", fileURL: URL(fileURLWithPath: "/tmp/3.aiff"), duration: 3600)
        #expect(track3600.formattedDuration == "60:00")
    }

    @Test @MainActor func masterControlsClampAndPreserveMuteLevel() {
        let playback = AudioPlaybackController()
        playback.volume = 2
        #expect(playback.volume == 1)
        playback.volume = -1
        #expect(playback.volume == 0)
        playback.volume = 0.42
        playback.isMuted = true
        #expect(playback.volume == 0.42)
        playback.isMuted = false
        #expect(playback.volume == 0.42)
        playback.balance = 2
        #expect(playback.balance == 1)
        playback.balance = -2
        #expect(playback.balance == -1)
        playback.balance = .nan
        #expect(playback.balance == 0)
        playback.softwareBoostDB = 8.0
        #expect(playback.softwareBoostDB == 6.0)
        playback.softwareBoostDB = -2.0
        #expect(playback.softwareBoostDB == 0.0)
        playback.softwareBoostDB = 3.5
        #expect(playback.softwareBoostDB == 3.5)
        playback.volume = 0.8
        #expect(playback.softwareBoostDB == 0.0)

        var objectWillChangeCount = 0
        let cancellable = playback.objectWillChange.sink { _ in
            objectWillChangeCount += 1
        }
        defer { cancellable.cancel() }

        var emittedLevels: [AudioPlaybackController.MasterAudioLevels] = []
        let levelsCancellable = playback.masterLevelsPublisher.sink { levels in
            emittedLevels.append(levels)
        }
        defer { levelsCancellable.cancel() }

        playback.setCombinedMasterLevel(volume: 0.65, softwareBoostDB: 0.0)
        playback.setCombinedMasterLevel(volume: 1.0, softwareBoostDB: 2.5)
        playback.balance = -0.35
        #expect(objectWillChangeCount == 0)
        #expect(emittedLevels.last?.volume == 1.0)
        #expect(emittedLevels.last?.softwareBoostDB == 2.5)
        #expect(abs((emittedLevels.last?.balance ?? 0) - (-0.35)) < 0.001)
    }

    @Test func rackBreakpointFits() {
        for width: CGFloat in [859, 860, 1024, 1920, 3840] {
            let size = CGSize(width: width, height: width > 2000 ? 2120 : 720)
            for error in [false, true] {
                let layout = HardwareDeckLayout(availableSize: size, hasError: error)
                if width < 860 {
                    #expect(layout.baseSize.width == DeckMetrics.deckWidth)
                    #expect(layout.wingSpacing == 0)
                } else {
                    #expect(layout.wingSpacing >= DeckMetrics.wingSpacing)
                    #expect(layout.wingSpacing <= DeckMetrics.maxWingSpacing)
                    #expect(layout.baseSize.width >= DeckMetrics.rackWidth)
                }
                #expect(layout.baseSize.width * layout.scale <= size.width - 48 + 0.001)
                #expect(layout.baseSize.height * layout.scale <= size.height - 36 + 0.001)
            }
        }

        let narrowRack = HardwareDeckLayout(availableSize: CGSize(width: 860, height: 720), hasError: false)
        let fullHD = HardwareDeckLayout(availableSize: CGSize(width: 1920, height: 1040), hasError: false)
        let ultraHD = HardwareDeckLayout(availableSize: CGSize(width: 3840, height: 2120), hasError: false)
        #expect(fullHD.wingSpacing > narrowRack.wingSpacing)
        #expect(ultraHD.wingSpacing > narrowRack.wingSpacing)
    }
}

@Suite("Vectorized PCM regressions")
struct PCMPerformanceRegressionTests {
    @Test func stereoConversionPreservesEveryInt16ValueAndFrameOffsets() throws {
        var samples: [Int16] = []
        for value in Int(Int16.min)...Int(Int16.max) {
            samples.append(Int16(value))
            samples.append(Int16(-1 - value))
        }
        let data = samples.withUnsafeBytes { Data($0) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        for offset in [0, 13, 65_535] {
            let buffer = try #require(CDPCMStreamDecoder.makePCMBuffer(
                fromInt16LEStereoData: data, frameOffset: offset, frameCount: 65_536, outputFormat: format))
            let channels = try #require(buffer.floatChannelData)
            #expect(Int(buffer.frameLength) == 65_536 - offset)
            for channel in 0..<2 {
                let actual = Array(UnsafeBufferPointer(start: channels[channel], count: Int(buffer.frameLength)))
                let expected = (offset..<65_536).map { Float(samples[$0 * 2 + channel]) / 32768 }
                #expect(actual == expected)
            }
        }
        #expect(CDPCMStreamDecoder.makePCMBuffer(fromInt16LEStereoData: data,
            frameOffset: -1, frameCount: 1, outputFormat: format) == nil)
    }

    @Test func fileDecoderPreservesMonoAndStereoLittleEndianPCM() throws {
        for channelCount in [1, 2] {
            let samples: [Int16] = (0..<(257 * channelCount)).map { Int16(truncatingIfNeeded: $0 * 257 - 32768) }
            let pcm = samples.withUnsafeBytes { Data($0) }
            var wav = Data("RIFF".utf8)
            func append<T: FixedWidthInteger>(_ value: T) {
                var littleEndian = value.littleEndian
                withUnsafeBytes(of: &littleEndian) { wav.append(contentsOf: $0) }
            }
            append(UInt32(36 + pcm.count))
            wav.append(Data("WAVEfmt ".utf8))
            append(UInt32(16)); append(UInt16(1)); append(UInt16(channelCount))
            append(UInt32(44_100)); append(UInt32(44_100 * channelCount * 2))
            append(UInt16(channelCount * 2)); append(UInt16(16))
            wav.append(Data("data".utf8)); append(UInt32(pcm.count)); wav.append(pcm)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
            try wav.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let decoder = try CDPCMStreamDecoder(url: url)
            defer { decoder.close() }
            let buffer = try #require(try decoder.readBuffer(startFrame: 7, frameCount: 1000))
            let channels = try #require(buffer.floatChannelData)
            #expect(buffer.frameLength == 250)
            for channel in 0..<channelCount {
                let actual = Array(UnsafeBufferPointer(start: channels[channel], count: 250))
                let expected = (7..<257).map { Float(samples[$0 * channelCount + channel]) / 32768 }
                #expect(actual == expected)
            }
        }
    }

    @Test func vectorPeaksMatchScalarReferenceAcrossUnalignedChunkBoundaries() {
        let frames = 31_127
        let bucketCount = 240
        var samples = [Int16](repeating: 0, count: frames * 2)
        // Sparse isolated transients catch approximations that skip sample positions.
        for frame in stride(from: 3, to: frames, by: 137) {
            samples[frame * 2 + frame % 2] = Int16(truncatingIfNeeded: frame * 193)
        }
        samples[frames * 2 - 1] = .min
        var expected = [Float](repeating: 0, count: bucketCount)
        for frame in 0..<frames {
            let bucket = frame * bucketCount / frames
            for channel in 0..<2 {
                expected[bucket] = max(expected[bucket], abs(Float(samples[frame * 2 + channel])) / 32768)
            }
        }
        let data = samples.withUnsafeBytes { Data($0) }
        var actual = [Float](repeating: 0, count: bucketCount)
        for start in stride(from: 0, to: frames, by: 997) {
            let end = min(frames, start + 997)
            WaveformPeakAnalyzer.accumulate(into: &actual, chunkData: data.subdata(in: start * 4..<end * 4),
                startFrame: Int64(start), totalFrames: Int64(frames), bucketCount: bucketCount)
        }
        #expect(actual == expected)
        #expect(actual.last == 1)
    }

    @Test func backgroundScanRejectsUnknownAndRemoteSources() {
        #expect(!WaveformPeakAnalyzer.allowsBackgroundScan(for: URL(string: "https://example.invalid/track.wav")!))
        #expect(!WaveformPeakAnalyzer.allowsBackgroundScan(for:
            FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        #expect(WaveformPeakAnalyzer.allowsBackgroundScan(for: FileManager.default.temporaryDirectory))
    }
}

@Suite("Optical Deck Background Customization Tests")
struct OpticalBackdropConfigurationTests {
    @Test func backdropColorClampsComputesHexAndPersistsAcrossDefaults() {
        let suiteName = "com.iDigiPlayer.tests.backdrop.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(OpticalBackdropDefaults.loadPreset(from: defaults) == .default)
        #expect(OpticalBackdropDefaults.loadCustomMode(from: defaults) == .color)
        #expect(OpticalBackdropDefaults.loadCustomImageFit(from: defaults) == .fill)
        #expect(OpticalBackdropDefaults.loadCustomImageDimming(from: defaults) == 0.25)

        let clamped = OpticalBackdropColor(red: 1.5, green: -0.25, blue: 0.5)
        #expect(clamped.red == 1.0)
        #expect(clamped.green == 0.0)
        #expect(clamped.blue == 0.5)
        #expect(clamped.hexString == "#FF0080")
        #expect(clamped.harmonizedGradientColors.count == 4)

        OpticalBackdropDefaults.saveCustomColor(clamped, to: defaults)
        let loaded = OpticalBackdropDefaults.loadCustomColor(from: defaults)
        #expect(loaded == clamped)

        defaults.set(OpticalDeckBackgroundPreset.albumRainfall.rawValue, forKey: OpticalBackdropDefaults.presetKey)
        defaults.set(OpticalCustomBackgroundMode.image.rawValue, forKey: OpticalBackdropDefaults.customModeKey)
        defaults.set(OpticalCustomImageFitMode.fit.rawValue, forKey: OpticalBackdropDefaults.customImageFitKey)
        defaults.set(2.0, forKey: OpticalBackdropDefaults.customImageDimmingKey)

        #expect(OpticalBackdropDefaults.loadPreset(from: defaults) == .albumRainfall)
        #expect(OpticalBackdropDefaults.loadCustomMode(from: defaults) == .image)
        #expect(OpticalBackdropDefaults.loadCustomImageFit(from: defaults) == .fit)
        #expect(OpticalBackdropDefaults.loadCustomImageDimming(from: defaults) == 0.85)
    }

    @Test func christmasThemeTogglesOpticalBackdropAndBuildsSnowDrifts() {
        let suiteName = "com.iDigiPlayer.tests.christmasTheme.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(!AppThemeDefaults.isChristmasThemeEnabled(in: defaults))
        AppThemeDefaults.setChristmasThemeEnabled(true, defaults: defaults)
        #expect(AppThemeDefaults.isChristmasThemeEnabled(in: defaults))
        #expect(OpticalBackdropDefaults.loadPreset(from: defaults) == .christmas)

        AppThemeDefaults.setChristmasThemeEnabled(false, defaults: defaults)
        #expect(!AppThemeDefaults.isChristmasThemeEnabled(in: defaults))
        #expect(OpticalBackdropDefaults.loadPreset(from: defaults) == .default)

        // Explicit custom backdrops are preserved across Christmas Theme toggles.
        defaults.set(OpticalDeckBackgroundPreset.custom.rawValue, forKey: OpticalBackdropDefaults.presetKey)
        AppThemeDefaults.setChristmasThemeEnabled(true, defaults: defaults)
        #expect(OpticalBackdropDefaults.loadPreset(from: defaults) == .custom)

        let path = SnowDriftPathBuilder.cgPath(width: 140, height: 10, cornerRadius: 6, seed: 42, flipped: true)
        #expect(!path.isEmpty)
        #expect(path.boundingBox.width > 100)
        let buttonSnowPath = FittedButtonSnowCapShape(seed: 3).path(in: CGRect(x: 0, y: 0, width: 44, height: 5))
        #expect(!buttonSnowPath.isEmpty)
        #expect(!ChristmasSnowTextureCache.flakes.isEmpty)
    }

    @Test func seasonalThemeAutoEnablesInDecemberRespectsDismissalAndResetsInJanuary() throws {
        let suiteName = "com.iDigiPlayer.tests.seasonalDecember.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let decDate = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 14)))
        let janDate = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 2)))

        // Auto-enables in December.
        AppThemeDefaults.syncSeasonalThemeIfNeeded(date: decDate, defaults: defaults, calendar: calendar)
        #expect(AppThemeDefaults.isChristmasThemeEnabled(in: defaults))

        // Turns back off in January when it was auto-enabled.
        AppThemeDefaults.syncSeasonalThemeIfNeeded(date: janDate, defaults: defaults, calendar: calendar)
        #expect(!AppThemeDefaults.isChristmasThemeEnabled(in: defaults))

        // Re-enables in December, then respects an explicit user turn-off during that December.
        AppThemeDefaults.syncSeasonalThemeIfNeeded(date: decDate, defaults: defaults, calendar: calendar)
        #expect(AppThemeDefaults.isChristmasThemeEnabled(in: defaults))
        AppThemeDefaults.setChristmasThemeEnabled(false, defaults: defaults, isUserOverride: true, date: decDate, calendar: calendar)
        AppThemeDefaults.syncSeasonalThemeIfNeeded(date: decDate, defaults: defaults, calendar: calendar)
        #expect(!AppThemeDefaults.isChristmasThemeEnabled(in: defaults))

        // Manual activation outside December is preserved.
        AppThemeDefaults.setChristmasThemeEnabled(true, defaults: defaults, isUserOverride: true, date: janDate, calendar: calendar)
        AppThemeDefaults.syncSeasonalThemeIfNeeded(date: janDate, defaults: defaults, calendar: calendar)
        #expect(AppThemeDefaults.isChristmasThemeEnabled(in: defaults))
    }

    @Test func customBackdropImageStoreDownsamplesPersistsAndClearsCleanly() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("iDigiBackdropTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let suiteName = "com.iDigiPlayer.tests.backdropStore.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Create a 400x200 source PNG on disk.
        let sourceURL = tempDir.appendingPathComponent("source.png")
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: 400,
            height: 200,
            bitsPerComponent: 8,
            bytesPerRow: 400 * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.7, blue: 0.3, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
        let cg = try #require(ctx.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(sourceURL as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, nil)
        #expect(CGImageDestinationFinalize(dest))

        let store = CustomBackdropImageStore(directoryURL: tempDir.appendingPathComponent("Store", isDirectory: true))
        let imported = try #require(store.importImage(from: sourceURL, maxPixelSize: 160, defaults: defaults))
        #expect(store.hasStoredImage)

        let importedCG = try #require(imported.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(max(importedCG.width, importedCG.height) <= 160)
        #expect(importedCG.width == 160)
        #expect(importedCG.height == 80)

        let rev = defaults.integer(forKey: OpticalBackdropDefaults.customImageRevisionKey)
        #expect(rev == 1)

        let reloaded = try #require(store.loadImage(revision: rev, maxPixelSize: 160))
        let reloadedCG = try #require(reloaded.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(reloadedCG.width == 160)

        store.clearImage(defaults: defaults)
        #expect(!store.hasStoredImage)
        let clearedRev = defaults.integer(forKey: OpticalBackdropDefaults.customImageRevisionKey)
        #expect(clearedRev == 2)
        #expect(store.loadImage(revision: clearedRev) == nil)
    }
}
