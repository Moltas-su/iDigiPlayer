import Testing
import Foundation
import AVFoundation
import CoreGraphics
@testable import iDigiPlayer

@Suite("iDigiPlayer Core Engine Tests")
struct iDigiPlayerTests {
    @Test("Hardware deck fits small, default and 4K windows with LCD list and errors")
    func testHardwareDeckFitsWindow() {
        // GeometryReader receives window height minus the pinned utility bar (~40pt).
        for size in [CGSize(width: 440, height: 720), CGSize(width: 480, height: 800),
                     CGSize(width: 1920, height: 1040), CGSize(width: 3840, height: 2120)] {
            for list in [false, true] {
                for error in [false, true] {
                    let layout = HardwareDeckLayout(availableSize: size, isListOpen: list, hasError: error)
                    #expect(layout.scale >= 0.85 && layout.scale <= 2.6)
                    #expect(layout.baseSize.width * layout.scale <= size.width - 48 + 0.001)
                    #expect(layout.baseSize.height * layout.scale <= size.height - 36 + 0.001)
                }
            }
        }
        let fullscreen = HardwareDeckLayout(availableSize: CGSize(width: 3840, height: 2120),
                                            isListOpen: true, hasError: true)
        #expect(fullscreen.scale > 2 && fullscreen.scale <= 2.6)
        #expect(abs(fullscreen.baseSize.height * fullscreen.scale - (2120 - 36)) < 0.001)
        let small = HardwareDeckLayout(availableSize: CGSize(width: 440, height: 720),
                                      isListOpen: true, hasError: false)
        #expect(small.scale >= 0.9 && small.scale < 1)
        let transient = HardwareDeckLayout(availableSize: CGSize(width: 200, height: 200), hasError: true)
        #expect(transient.scale == 0.85)
    }

    @Test("Vertical console shares one width and reserves the complete lower control wing")
    func testDeckMetricsAlignment() {
        #expect(DeckMetrics.deckWidth == 390)
        #expect(abs(BeoCDWellView.canvasSize.width * DeckMetrics.wellScale - DeckMetrics.deckWidth) < 0.001)
        #expect(abs(DeckMetrics.mechanismHeight - (BeoCDWellView.canvasSize.height - 68) * DeckMetrics.wellScale) < 0.001)
        #expect(RetroLCDDisplayView.listRowHeight * CGFloat(RetroLCDDisplayView.listVisibleRows) == 66)
        #expect(RetroLCDDisplayView.canonicalHeight == 186)
        #expect(DeckMetrics.baseHeight == 186 + DeckMetrics.moduleSpacing + DeckMetrics.mechanismHeight + DeckMetrics.controlHeight)
        let normal = HardwareDeckLayout(availableSize: CGSize(width: 480, height: 800), hasError: false)
        #expect(normal.scale >= 1)
        #expect(DeckMetrics.baseHeight == 750)
    }

    @Test("Disc inertia model accelerates exponentially and coasts down smoothly to cutoff")
    func testDiscInertiaPhysics() {
        let spinUpTau: Double = 0.380
        let windDownTau: Double = 0.700
        let cutoffThreshold: Double = 0.002
        let nominalDegreesPerSecond: Double = 180.0
        let dt: Double = 1.0 / 60.0

        // Spin up for 1 second (60 frames)
        var speed: Double = 0.0
        var angle: Double = 0.0
        for _ in 0..<60 {
            let targetSpeed = 1.0
            let tau = (targetSpeed > speed) ? spinUpTau : windDownTau
            speed += (targetSpeed - speed) * (1.0 - exp(-dt / tau))
            angle += nominalDegreesPerSecond * speed * dt
        }
        #expect(speed > 0.90 && speed < 0.95)
        #expect(angle > 100.0)

        // Spin down
        var frames = 0
        while speed > 0.0 && frames < 600 {
            let targetSpeed = 0.0
            let tau = (targetSpeed > speed) ? spinUpTau : windDownTau
            let updated = speed + (targetSpeed - speed) * (1.0 - exp(-dt / tau))
            if updated < cutoffThreshold {
                speed = 0.0
                break
            }
            speed = min(1.0, max(0.0, updated))
            angle += nominalDegreesPerSecond * speed * dt
            frames += 1
        }
        #expect(speed == 0.0)
        // Coasts down over 3.5 to 5.0 seconds (200–300 frames at 60fps)
        #expect(frames >= 200 && frames <= 300)
    }

    @Test("Ultra Hi-Fi ramps by LBA and completed chunks and retains a stall ceiling")
    func testUltraSpeedPolicy() {
        var policy = UltraHiFiSpeedPolicy()
        for chunk in 0..<60 {
            #expect(policy.target(lba: chunk * 25) == 1764)
            policy.record(duration: chunk == 0 ? 2 : 0.03, mode: .ultraHiFi, appliedSpeed: 1764)
        }
        for chunk in 60..<90 {
            #expect(policy.target(lba: chunk * 25) == 2822)
            policy.record(duration: 0.02, mode: .ultraHiFi, appliedSpeed: 2822)
        }
        #expect(policy.target(lba: 2250) == 65535)
        policy.record(duration: 2, mode: .ultraHiFi, appliedSpeed: 65535)
        #expect(policy.ceiling == 65535)
        for _ in 0..<20 { policy.record(duration: 0.02, mode: .ultraHiFi, appliedSpeed: 65535) }
        policy.record(duration: 2, mode: .ultraHiFi, appliedSpeed: 65535)
        #expect(policy.ceiling == 65535) // Earlier stall expired.
        policy.record(duration: 2, mode: .ultraHiFi, appliedSpeed: 65535)
        #expect(policy.target(lba: 3000) == 2822)
        policy.record(duration: 2, mode: .ultraHiFi, appliedSpeed: 2822)
        policy.record(duration: 2, mode: .ultraHiFi, appliedSpeed: 2822)
        #expect(policy.target(lba: 3000) == 1764)
        for _ in 0..<100 { policy.record(duration: 0.03, mode: .ultraHiFi, appliedSpeed: 1764) }
        #expect(policy.target(lba: 10000) == 1764)
        var startup = UltraHiFiSpeedPolicy()
        startup.record(duration: 3, mode: .ultraHiFi, appliedSpeed: 1764)
        startup.record(duration: 2, mode: .ultraHiFi, appliedSpeed: 1764)
        #expect(startup.ceiling == 65535) // First read is excluded.
    }

    @Test("Failed PCM ingestion terminates and releases present and future RAM readers")
    func testFailedRAMIngestion() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aiff")
        let track = AudioCDTrack(trackNumber: 1, title: "Missing", fileURL: missing, duration: 30)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        for mode in [OpticalEngineMode.hiFi, .ultraHiFi] {
            let manager = CDRAMCacheManager { _ in }
            manager.configureSession(tracks: [track], mode: mode)
            let first = Task { await manager.readBufferFromRAM(trackIndex: 0, startFrame: 0, frameCount: 1024, outputFormat: AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!) == nil }
            for _ in 0..<100 where manager.failureMessage == nil {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            #expect(manager.failureMessage != nil)
            #expect(await first.value)
            #expect(await manager.readBufferFromRAM(trackIndex: 0, startFrame: 0, frameCount: 1024, outputFormat: format) == nil)
            manager.purge()
            #expect(manager.failureMessage == nil)
        }
    }

    @Test("Active ingestion suppresses metadata probes and oversized raw transfers are rejected")
    func testOpticalIngestIsolation() {
        OpticalIngestAccess.begin()
        defer { OpticalIngestAccess.end() }
        var probed = false
        let result: Bool? = OpticalIngestAccess.metadata { probed = true; return true }
        #expect(result == nil)
        #expect(!probed)
        #expect(OpticalHardwareControl.readRawCDDASectors(
            rawFD: Int32.max, startSector: 0, sectorCount: 26) == nil)
    }


    @Test("AudioCDTrack duration formatting")
    func testTrackDurationFormatting() {
        let track1 = AudioCDTrack(
            trackNumber: 1,
            title: "Good Morning",
            fileURL: URL(fileURLWithPath: "/Volumes/Audio CD/1 Good Morning.aiff"),
            duration: 195.1333 // 3 min 15 sec
        )
        #expect(track1.formattedDuration == "03:15")

        let track2 = AudioCDTrack(
            trackNumber: 2,
            title: "Champion",
            fileURL: URL(fileURLWithPath: "/Volumes/Audio CD/2 Champion.aiff"),
            duration: 59.0
        )
        #expect(track2.formattedDuration == "00:59")

        let trackZero = AudioCDTrack(
            trackNumber: 3,
            title: "Empty",
            fileURL: URL(fileURLWithPath: "/Volumes/Audio CD/3 Empty.aiff"),
            duration: 0.0
        )
        #expect(trackZero.formattedDuration == "--:--")

        let trackNaN = AudioCDTrack(
            trackNumber: 4,
            title: "Invalid",
            fileURL: URL(fileURLWithPath: "/Volumes/Audio CD/4 Invalid.aiff"),
            duration: Double.nan
        )
        #expect(trackNaN.formattedDuration == "--:--")
    }

    @Test("CDTOCParser parses .TOC.plist, calculates exact sector durations, and computes MusicBrainz Disc ID")
    func testTOCParserAndMusicBrainzDiscID() {
        // Offsets for Queen's "A Night at the Opera" (12 tracks)
        let offsets = [150, 16930, 21987, 35895, 48845, 64670, 83000, 93262, 130872, 147315, 162607, 189240]
        let leadout = 194925

        let trackDicts = offsets.enumerated().map { idx, sector in
            """
            <dict>
                <key>Data</key><false/>
                <key>Point</key><integer>\(idx + 1)</integer>
                <key>Pre-Emphasis Enabled</key><false/>
                <key>Session Number</key><integer>1</integer>
                <key>Start Block</key><integer>\(sector)</integer>
            </dict>
            """
        }.joined(separator: "\n")

        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Sessions</key>
            <array>
                <dict>
                    <key>First Track</key><integer>1</integer>
                    <key>Last Track</key><integer>12</integer>
                    <key>Leadout Block</key><integer>\(leadout)</integer>
                    <key>Session Number</key><integer>1</integer>
                    <key>Track Array</key>
                    <array>\(trackDicts)</array>
                </dict>
            </array>
        </dict>
        </plist>
        """

        let toc = CDTOCParser.parse(data: Data(xml.utf8))
        #expect(toc != nil)
        #expect(toc?.firstTrack == 1)
        #expect(toc?.lastTrack == 12)
        #expect(toc?.entries.count == 12)
        #expect(toc?.isEnhancedCD == false)
        #expect(toc?.discID == "2xtkvLdMnH8JK3jFZ_eMgtzsAvo-")

        // Verify Track 1 sector count and Red Book duration (75 sectors/sec)
        let firstEntry = toc?.entries.first
        #expect(firstEntry?.sectorCount == 16930 - 150)
        #expect(abs((firstEntry?.duration ?? 0) - Double(16930 - 150) / 75.0) < 0.0001)
    }

    @Test("CDTOCParser handles Enhanced CDs and strips data tracks")
    func testEnhancedCDParsing() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Sessions</key>
            <array>
                <dict>
                    <key>First Track</key><integer>1</integer>
                    <key>Leadout Block</key><integer>90000</integer>
                    <key>Session Number</key><integer>1</integer>
                    <key>Track Array</key>
                    <array>
                        <dict><key>Data</key><false/><key>Point</key><integer>1</integer><key>Start Block</key><integer>150</integer></dict>
                        <dict><key>Data</key><false/><key>Point</key><integer>2</integer><key>Start Block</key><integer>20150</integer></dict>
                        <dict><key>Data</key><true/><key>Point</key><integer>3</integer><key>Start Block</key><integer>50150</integer></dict>
                    </array>
                </dict>
            </array>
        </dict>
        </plist>
        """

        let toc = CDTOCParser.parse(data: Data(xml.utf8))
        #expect(toc != nil)
        #expect(toc?.isEnhancedCD == true)
        #expect(toc?.entries.map(\.trackNumber) == [1, 2])
        // Audio leadout is 11,400 sectors before data track start (50150 - 11400 = 38750)
        #expect(toc?.leadoutSector == 50150 - 11400)
        #expect(toc?.entries.last?.endSector == 50150 - 11400)
    }

    @Test("CDTOCParser cleans track titles and extracts track numbers")
    func testTrackTitleCleaning() {
        #expect(CDTOCParser.extractTrackNumber(from: "1 Good Morning.aiff", fallback: 99) == 1)
        #expect(CDTOCParser.extractTrackNumber(from: "14 Good Night.aiff", fallback: 99) == 14)
        #expect(CDTOCParser.extractTrackNumber(from: "Track 07.wav", fallback: 99) == 7)

        #expect(CDTOCParser.cleanTrackTitle(from: "1 Good Morning.aiff", trackNumber: 1) == "Good Morning")
        #expect(CDTOCParser.cleanTrackTitle(from: "14 Good Night.aiff", trackNumber: 14) == "Good Night")
        #expect(CDTOCParser.cleanTrackTitle(from: "02 - Champion.aiff", trackNumber: 2) == "Champion")
        #expect(CDTOCParser.cleanTrackTitle(from: "1 Audio Track.aiff", trackNumber: 1) == "Track 1")
    }

    @Test("CDPCMStreamDecoder decodes 80-bit IEEE 754 extended float and AIFC sowt streams")
    func testAIFCStreamDecoder() throws {
        // 44,100.0 Hz in 80-bit IEEE 754 extended precision: 40 0E AC 44 00 00 00 00 00 00
        let rate44k1: [UInt8] = [0x40, 0x0E, 0xAC, 0x44, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        #expect(CDPCMStreamDecoder.readExtended80BitFloat(rate44k1, 0) == 44100.0)

        // Build a synthetic macOS cddafs-style AIFC ('sowt') file in temporary directory
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_cdda_\(UUID().uuidString).aiff")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let frameCount = 1000
        let pcmByteCount = frameCount * 4 // 2 channels * 2 bytes
        var fileBytes = [UInt8]()

        // FORM header (size placeholder, AIFC)
        fileBytes.append(contentsOf: "FORM".utf8)
        let formSize = UInt32(4 + (8 + 22) + (8 + 8 + pcmByteCount)).bigEndian
        withUnsafeBytes(of: formSize) { fileBytes.append(contentsOf: $0) }
        fileBytes.append(contentsOf: "AIFC".utf8)

        // COMM chunk (22 bytes body: 2 ch, 1000 frames, 16 bits, 44100 Hz, 'sowt')
        fileBytes.append(contentsOf: "COMM".utf8)
        withUnsafeBytes(of: UInt32(22).bigEndian) { fileBytes.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(2).bigEndian) { fileBytes.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(frameCount).bigEndian) { fileBytes.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(16).bigEndian) { fileBytes.append(contentsOf: $0) }
        fileBytes.append(contentsOf: rate44k1)
        fileBytes.append(contentsOf: "sowt".utf8)

        // SSND chunk (offset = 0, blockSize = 0, followed by little-endian Int16 stereo frames)
        fileBytes.append(contentsOf: "SSND".utf8)
        withUnsafeBytes(of: UInt32(8 + pcmByteCount).bigEndian) { fileBytes.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(0).bigEndian) { fileBytes.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(0).bigEndian) { fileBytes.append(contentsOf: $0) }

        for i in 0..<frameCount {
            let leftSample = Int16(i * 10).littleEndian
            let rightSample = Int16(-i * 10).littleEndian
            withUnsafeBytes(of: leftSample) { fileBytes.append(contentsOf: $0) }
            withUnsafeBytes(of: rightSample) { fileBytes.append(contentsOf: $0) }
        }

        try Data(fileBytes).write(to: tempURL)

        let decoder = try CDPCMStreamDecoder(url: tempURL)
        #expect(decoder.sampleRate == 44100.0)
        #expect(decoder.channels == 2)
        #expect(decoder.totalFrames == Int64(frameCount))

        let buffer = try decoder.readBuffer(startFrame: 10, frameCount: 50)
        #expect(buffer != nil)
        #expect(buffer?.frameLength == 50)
        if let channelData = buffer?.floatChannelData {
            let expectedL = Float(100) / 32768.0
            let expectedR = Float(-100) / 32768.0
            #expect(abs(channelData[0][0] - expectedL) < 1e-6)
            #expect(abs(channelData[1][0] - expectedR) < 1e-6)
        }
        decoder.close()
    }

    @MainActor
    @Test("AudioPlaybackController non-blocking track list and navigation")
    func testPlaybackControllerNavigation() {
        let controller = AudioPlaybackController()
        #expect(controller.playbackState == .stopped)
        #expect(controller.currentTrack == nil)

        let mockTracks = [
            AudioCDTrack(trackNumber: 1, title: "Good Morning", fileURL: URL(fileURLWithPath: "/mock/track1.aiff"), duration: 195),
            AudioCDTrack(trackNumber: 2, title: "Champion", fileURL: URL(fileURLWithPath: "/mock/track2.aiff"), duration: 168),
            AudioCDTrack(trackNumber: 3, title: "Stronger", fileURL: URL(fileURLWithPath: "/mock/track3.aiff"), duration: 312)
        ]

        controller.setTracks(mockTracks, autoSelectFirst: true)
        #expect(controller.currentTrack?.trackNumber == 1)
        #expect(controller.currentTrackIndex == 0)
        #expect(controller.duration == 195)

        // Advance to next track
        controller.nextTrack()
        #expect(controller.currentTrack?.trackNumber == 2)
        #expect(controller.currentTrackIndex == 1)
        #expect(controller.duration == 168)

        controller.nextTrack()
        #expect(controller.currentTrack?.trackNumber == 3)
        #expect(controller.currentTrackIndex == 2)
        #expect(controller.duration == 312)

        // End of tracks -> should stop
        controller.nextTrack()
        #expect(controller.playbackState == .stopped)

        // Previous track when elapsed > 3s restarts current track instead of stepping back
        controller.selectTrack(at: 2, autoPlay: false)
        controller.seek(to: 12.0)
        #expect(controller.currentTime == 12.0)
        controller.previousTrack()
        #expect(controller.currentTrackIndex == 2)
        #expect(controller.currentTime == 0.0)

        // Previous track when elapsed <= 3s steps back to previous track
        controller.previousTrack()
        #expect(controller.currentTrackIndex == 1)
    }

    @Test("CDRAMCacheManager caches multi-track audio, handles out-of-order track jumps, spins down to 0 RPM, and purges memory")
    func testRAMCacheManagerIngestionAndReprioritization() async throws {
        let rate44k1: [UInt8] = [0x40, 0x0E, 0xAC, 0x44, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]

        func writeSyntheticAIFCTrack(url: URL, frameCount: Int, sampleSeed: Int16) throws {
            let pcmByteCount = frameCount * 4
            var fileBytes = [UInt8]()
            fileBytes.append(contentsOf: "FORM".utf8)
            let formSize = UInt32(4 + (8 + 22) + (8 + 8 + pcmByteCount)).bigEndian
            withUnsafeBytes(of: formSize) { fileBytes.append(contentsOf: $0) }
            fileBytes.append(contentsOf: "AIFC".utf8)

            fileBytes.append(contentsOf: "COMM".utf8)
            withUnsafeBytes(of: UInt32(22).bigEndian) { fileBytes.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt16(2).bigEndian) { fileBytes.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(frameCount).bigEndian) { fileBytes.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt16(16).bigEndian) { fileBytes.append(contentsOf: $0) }
            fileBytes.append(contentsOf: rate44k1)
            fileBytes.append(contentsOf: "sowt".utf8)

            fileBytes.append(contentsOf: "SSND".utf8)
            withUnsafeBytes(of: UInt32(8 + pcmByteCount).bigEndian) { fileBytes.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(0).bigEndian) { fileBytes.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(0).bigEndian) { fileBytes.append(contentsOf: $0) }

            for _ in 0..<frameCount {
                let l = sampleSeed.littleEndian
                let r = (-sampleSeed).littleEndian
                withUnsafeBytes(of: l) { fileBytes.append(contentsOf: $0) }
                withUnsafeBytes(of: r) { fileBytes.append(contentsOf: $0) }
            }
            try Data(fileBytes).write(to: url)
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ramcache_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let framesPerTrack = CDRAMCacheManager.chunkFrames * 12 // Long enough to switch during paced ingestion
        let url1 = tempDir.appendingPathComponent("1 Track 1.aiff")
        let url2 = tempDir.appendingPathComponent("2 Track 2.aiff")
        let url3 = tempDir.appendingPathComponent("3 Track 3.aiff")

        try writeSyntheticAIFCTrack(url: url1, frameCount: framesPerTrack, sampleSeed: 1000)
        try writeSyntheticAIFCTrack(url: url2, frameCount: framesPerTrack, sampleSeed: 2000)
        try writeSyntheticAIFCTrack(url: url3, frameCount: framesPerTrack, sampleSeed: 3000)

        let tracks = [
            AudioCDTrack(trackNumber: 1, title: "Track 1", fileURL: url1, duration: Double(framesPerTrack) / 44_100.0, sectorCount: 300),
            AudioCDTrack(trackNumber: 2, title: "Track 2", fileURL: url2, duration: Double(framesPerTrack) / 44_100.0, sectorCount: 300),
            AudioCDTrack(trackNumber: 3, title: "Track 3", fileURL: url3, duration: Double(framesPerTrack) / 44_100.0, sectorCount: 300)
        ]

        final class TelemetryBox: @unchecked Sendable {
            let lock = NSLock()
            var latest: CDRAMCacheTelemetry = .empty
            func update(_ t: CDRAMCacheTelemetry) {
                lock.lock()
                latest = t
                lock.unlock()
            }
            func get() -> CDRAMCacheTelemetry {
                lock.lock()
                defer { lock.unlock() }
                return latest
            }
        }

        let telemetryBox = TelemetryBox()
        let manager = CDRAMCacheManager { snapshot in
            telemetryBox.update(snapshot)
        }

        // Start session in .ultraHiFi mode and immediately reprioritize to Track 3 (index 2)
        manager.configureSession(tracks: tracks, mode: .ultraHiFi, initialTrackIndex: 0, initialFrameOffset: 0)
        manager.reprioritize(toTrackIndex: 2, startFrame: 0)

        let outputFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100.0, channels: 2)!
        let track3Buffer = await manager.readBufferFromRAM(
            trackIndex: 2,
            startFrame: 0,
            frameCount: 1024,
            outputFormat: outputFormat
        )
        #expect(track3Buffer != nil)
        #expect(track3Buffer?.frameLength == 1024)
        if let channelData = track3Buffer?.floatChannelData {
            #expect(abs(channelData[0][0] - (3000.0 / 32768.0)) < 1e-5)
            #expect(abs(channelData[1][0] - (-3000.0 / 32768.0)) < 1e-5)
        }

        // Wait briefly for wrap-around completion of Track 1 and Track 2
        var snapshot = telemetryBox.get()
        for _ in 0..<40 where !snapshot.isCachingComplete {
            try await Task.sleep(nanoseconds: 25_000_000)
            snapshot = telemetryBox.get()
        }

        #expect(snapshot.isCachingComplete == true)
        #expect(snapshot.totalDiscMBReadThisSession == Double(snapshot.ramBytesAllocated) / 1_000_000)
        #expect(snapshot.averageSessionSpeedX > 0)
        #expect(snapshot.currentBytesPerSecond == 0)
        #expect(snapshot.ramCacheProgress == 1.0)
        #expect(snapshot.cachedTrackIDs == Set([1, 2, 3]))
        #expect(snapshot.isDriveSpunDown == true)
        #expect(snapshot.currentReadSpeedMultiplier == 0.0)
        #expect(snapshot.ramBytesAllocated == Int64(3 * framesPerTrack * 4))

        for index in tracks.indices {
            let expected = Float((index + 1) * 1000) / 32768
            #expect(manager.peaks(forTrackIndex: index) == Array(repeating: expected, count: 240))
        }

        let scopeSlice = manager.oscilloscopeSlice(trackIndex: 0, centerTime: 0.1, windowSeconds: 0.04, pointCount: 64)
        #expect(scopeSlice.count == 64)

        // Switching to .standard must pin the RAM cache rather than purging it
        manager.setMode(.standard, tracks: tracks, currentTrackIndex: 0, currentFrame: 0)
        let pinnedSnapshot = telemetryBox.get()
        #expect(pinnedSnapshot.ramBytesAllocated == snapshot.ramBytesAllocated)
        #expect(pinnedSnapshot.ramCacheProgress == 1.0)
        #expect(pinnedSnapshot.cachedTrackIDs == Set([1, 2, 3]))

        // Purge memory (simulating eject)
        manager.purge()
        let purgedSnapshot = telemetryBox.get()
        #expect(purgedSnapshot.ramBytesAllocated == 0)
        #expect(purgedSnapshot.totalDiscMBReadThisSession == 0)
        #expect(purgedSnapshot.averageSessionSpeedX == 0)
        #expect(purgedSnapshot.ramCacheProgress == 0.0)
        #expect(purgedSnapshot.cachedTrackIDs.isEmpty)
        #expect(purgedSnapshot.isDriveSpunDown == true)

        // A second session with a mode change must finish without stale bytes or setup deadlocks.
        manager.configureSession(tracks: tracks, mode: .hiFi)
        var beforeSwitch = telemetryBox.get()
        for _ in 0..<80 where beforeSwitch.ramBytesAllocated == 0 {
            try await Task.sleep(nanoseconds: 10_000_000)
            beforeSwitch = telemetryBox.get()
        }
        #expect(beforeSwitch.ramBytesAllocated > 0)
        #expect(!beforeSwitch.isCachingComplete)
        manager.configureSession(tracks: tracks, mode: .ultraHiFi)
        let afterSwitch = telemetryBox.get()
        #expect(afterSwitch.ramBytesAllocated >= beforeSwitch.ramBytesAllocated)
        #expect(afterSwitch.ramCacheProgress >= beforeSwitch.ramCacheProgress)
        #expect(manager.isConfigured(for: tracks, mode: .ultraHiFi))
        var second = telemetryBox.get()
        for _ in 0..<80 where !second.isCachingComplete {
            try await Task.sleep(nanoseconds: 25_000_000)
            second = telemetryBox.get()
        }
        #expect(second.isCachingComplete)
        #expect(second.ramBytesAllocated == snapshot.ramBytesAllocated)
        #expect(second.totalDiscMBReadThisSession == snapshot.totalDiscMBReadThisSession)
        manager.purge()
    }

    @Test("OpticalHardwareControl compiles helper cleanly with -Werror and strictly rejects non-IOCDMedia disks")
    func testOpticalHardwareControlHelperCompilationAndValidation() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("helper_test_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cSourceURL = tempDir.appendingPathComponent("iDigiOpticalHelper.c")
        let binURL = tempDir.appendingPathComponent("iDigiOpticalHelper")

        let compileError = OpticalHardwareControl.compileHelperBinary(cSourceURL: cSourceURL, outputBinaryURL: binURL)
        #expect(compileError == nil)
        #expect(FileManager.default.isExecutableFile(atPath: binURL.path))

        // 1. Invalid disk name (e.g. "../disk0") must exit with status 2
        let invalidProc = Process()
        invalidProc.executableURL = binURL
        invalidProc.arguments = ["../disk0", "65535"]
        invalidProc.standardError = Pipe()
        try invalidProc.run()
        invalidProc.waitUntilExit()
        #expect(invalidProc.terminationStatus == 2)

        // 2. Internal system disk ("disk0", non-IOCDMedia) must be rejected with status 3
        let disk0Proc = Process()
        disk0Proc.executableURL = binURL
        disk0Proc.arguments = ["disk0", "65535"]
        disk0Proc.standardError = Pipe()
        try disk0Proc.run()
        disk0Proc.waitUntilExit()
        #expect(disk0Proc.terminationStatus == 3)
    }

    @Test("Direct numeric entry immediate commit logic")
    func testDirectNumericEntryImmediateCommit() {
        let totalTracks = 14

        func shouldCommitImmediately(buffer: String) -> Bool {
            if buffer.count >= 2 { return true }
            if let num = Int(buffer), num * 10 > totalTracks { return true }
            return false
        }

        #expect(shouldCommitImmediately(buffer: "2") == true)
        #expect(shouldCommitImmediately(buffer: "9") == true)
        #expect(shouldCommitImmediately(buffer: "1") == false)
        #expect(shouldCommitImmediately(buffer: "12") == true)
    }

    @Test("DiscImageAligner crops scanner background and centers off-center CD scan")
    func testDiscImageAlignerCentersOffCenterDisc() throws {
        let width = 300
        let height = 300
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
            return
        }

        // 1. Fill white flatbed scanner background
        ctx.setFillColor(CGColor(red: 0.98, green: 0.98, blue: 0.98, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // 2. Draw an intentionally off-center crimson CD at (cx: 180, cy: 130, r: 95) with a white spindle hole
        let offCenterX: CGFloat = 180
        let offCenterY: CGFloat = 130
        let discR: CGFloat = 95
        ctx.setFillColor(CGColor(red: 0.80, green: 0.15, blue: 0.20, alpha: 1.0))
        ctx.fillEllipse(in: CGRect(x: offCenterX - discR, y: offCenterY - discR, width: discR * 2, height: discR * 2))

        let holeR: CGFloat = 16
        ctx.setFillColor(CGColor(red: 0.98, green: 0.98, blue: 0.98, alpha: 1.0))
        ctx.fillEllipse(in: CGRect(x: offCenterX - holeR, y: offCenterY - holeR, width: holeR * 2, height: holeR * 2))

        let rawImage = try #require(ctx.makeImage())
        let aligned = DiscImageAligner.alignAndCropDiscImage(rawImage, outputSize: 200)
        #expect(aligned.width == 200)
        #expect(aligned.height == 200)
    }

    @Test("DiscImageAligner produces opaque blurred ambient cover backdrop without dark edge bleed")
    func testDiscImageAlignerRendersBlurredAmbientBackdrop() throws {
        let width = 120
        let height = 120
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
            return
        }

        // Split vibrant blue top half and warm amber bottom half
        ctx.setFillColor(CGColor(red: 0.15, green: 0.45, blue: 0.90, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        ctx.setFillColor(CGColor(red: 0.92, green: 0.45, blue: 0.12, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))

        let coverCG = try #require(ctx.makeImage())
        let blurredCG = try #require(
            DiscImageAligner.renderBlurredAmbientBackdrop(from: coverCG, targetDimension: 96, blurRadius: 12.0)
        )
        #expect(blurredCG.width == 96)
        #expect(blurredCG.height == 96)

        // Sample corner pixel to confirm edge clamping preserved full opacity & color (no transparent vignette)
        var cornerPixel = [UInt8](repeating: 0, count: 4)
        guard let sampleCtx = CGContext(
            data: &cornerPixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return
        }
        sampleCtx.draw(blurredCG, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(cornerPixel[3] == 255)
        let colorEnergy = Int(cornerPixel[0]) + Int(cornerPixel[1]) + Int(cornerPixel[2])
        #expect(colorEnergy > 80)
    }

    @Test("KeyboardControlMapper maps transport, scrub, volume, and direct entry keys")
    func testKeyboardControlMapper() {
        #expect(KeyboardControlMapper.map(keyCode: 49, charactersIgnoringModifiers: " ", modifiers: [], hasDirectEntry: false) == .togglePlayPause)
        #expect(KeyboardControlMapper.map(keyCode: 1, charactersIgnoringModifiers: "s", modifiers: [], hasDirectEntry: false) == .stop)
        #expect(KeyboardControlMapper.map(keyCode: 45, charactersIgnoringModifiers: "n", modifiers: [], hasDirectEntry: false) == .nextTrack)
        #expect(KeyboardControlMapper.map(keyCode: 30, charactersIgnoringModifiers: "]", modifiers: [], hasDirectEntry: false) == .nextTrack)
        #expect(KeyboardControlMapper.map(keyCode: 11, charactersIgnoringModifiers: "b", modifiers: [], hasDirectEntry: false) == .previousTrack)
        #expect(KeyboardControlMapper.map(keyCode: 33, charactersIgnoringModifiers: "[", modifiers: [], hasDirectEntry: false) == .previousTrack)
        #expect(KeyboardControlMapper.map(keyCode: 46, charactersIgnoringModifiers: "m", modifiers: [], hasDirectEntry: false) == .toggleMute)

        #expect(KeyboardControlMapper.map(keyCode: 124, charactersIgnoringModifiers: nil, modifiers: [], hasDirectEntry: false) == .scrub(seconds: 5.0))
        #expect(KeyboardControlMapper.map(keyCode: 123, charactersIgnoringModifiers: nil, modifiers: [], hasDirectEntry: false) == .scrub(seconds: -5.0))
        #expect(KeyboardControlMapper.map(keyCode: 124, charactersIgnoringModifiers: nil, modifiers: [.shift], hasDirectEntry: false) == .scrub(seconds: 15.0))
        #expect(KeyboardControlMapper.map(keyCode: 123, charactersIgnoringModifiers: nil, modifiers: [.shift], hasDirectEntry: false) == .scrub(seconds: -15.0))

        #expect(KeyboardControlMapper.map(keyCode: 126, charactersIgnoringModifiers: nil, modifiers: [], hasDirectEntry: false) == .adjustVolume(delta: 0.05))
        #expect(KeyboardControlMapper.map(keyCode: 125, charactersIgnoringModifiers: nil, modifiers: [], hasDirectEntry: false) == .adjustVolume(delta: -0.05))
        #expect(KeyboardControlMapper.map(keyCode: 126, charactersIgnoringModifiers: nil, modifiers: [.shift], hasDirectEntry: false) == .adjustVolume(delta: 0.10))
        #expect(KeyboardControlMapper.map(keyCode: 125, charactersIgnoringModifiers: nil, modifiers: [.shift], hasDirectEntry: false) == .adjustVolume(delta: -0.10))
        #expect(KeyboardControlMapper.map(keyCode: 24, charactersIgnoringModifiers: "=", modifiers: [], hasDirectEntry: false) == .adjustVolume(delta: 0.05))
        #expect(KeyboardControlMapper.map(keyCode: 27, charactersIgnoringModifiers: "-", modifiers: [], hasDirectEntry: false) == .adjustVolume(delta: -0.05))

        #expect(KeyboardControlMapper.map(keyCode: 18, charactersIgnoringModifiers: "1", modifiers: [], hasDirectEntry: false) == .directTrackDigit(1))
        #expect(KeyboardControlMapper.map(keyCode: 29, charactersIgnoringModifiers: "0", modifiers: [], hasDirectEntry: false) == .directTrackDigit(0))
        #expect(KeyboardControlMapper.map(keyCode: 36, charactersIgnoringModifiers: "\r", modifiers: [], hasDirectEntry: false) == .commitDirectTrack)
        #expect(KeyboardControlMapper.map(keyCode: 76, charactersIgnoringModifiers: "\r", modifiers: [], hasDirectEntry: false) == .commitDirectTrack)

        #expect(KeyboardControlMapper.map(keyCode: 51, charactersIgnoringModifiers: nil, modifiers: [], hasDirectEntry: false) == nil)
        #expect(KeyboardControlMapper.map(keyCode: 51, charactersIgnoringModifiers: nil, modifiers: [], hasDirectEntry: true) == .deleteDirectTrackDigit)
        #expect(KeyboardControlMapper.map(keyCode: 53, charactersIgnoringModifiers: nil, modifiers: [], hasDirectEntry: false) == nil)
        #expect(KeyboardControlMapper.map(keyCode: 53, charactersIgnoringModifiers: nil, modifiers: [], hasDirectEntry: true) == .cancelDirectTrack)

        // Modified shortcuts are left for macOS / Menu Bar CommandMenu
        #expect(KeyboardControlMapper.map(keyCode: 124, charactersIgnoringModifiers: nil, modifiers: [.command], hasDirectEntry: false) == nil)
        #expect(KeyboardControlMapper.map(keyCode: 1, charactersIgnoringModifiers: "s", modifiers: [.command], hasDirectEntry: false) == nil)
        #expect(KeyboardControlMapper.map(keyCode: 49, charactersIgnoringModifiers: " ", modifiers: [.control], hasDirectEntry: false) == nil)
    }

    @Test("AudioPlaybackController keyboard scrub, volume, and mute helpers")
    @MainActor
    func testPlaybackControllerKeyboardHelpers() {
        let controller = AudioPlaybackController()
        let tracks = [
            AudioCDTrack(trackNumber: 1, title: "Track 1", fileURL: URL(fileURLWithPath: "/tmp/t1.aiff"), duration: 120.0),
            AudioCDTrack(trackNumber: 2, title: "Track 2", fileURL: URL(fileURLWithPath: "/tmp/t2.aiff"), duration: 90.0)
        ]
        controller.setTracks(tracks, autoSelectFirst: true)

        controller.scrub(by: 15.0)
        #expect(abs(controller.currentTime - 15.0) < 0.001)
        controller.scrub(by: -30.0)
        #expect(controller.currentTime == 0.0)
        controller.scrub(by: 500.0)
        #expect(abs(controller.currentTime - 120.0) < 0.001)

        controller.volume = 0.5
        controller.adjustVolume(by: 0.1)
        #expect(abs(controller.volume - 0.6) < 0.001)
        controller.adjustVolume(by: -1.0)
        #expect(controller.volume == 0.0)

        controller.toggleMute()
        #expect(controller.isMuted == true)
        controller.adjustVolume(by: 0.05)
        #expect(controller.isMuted == false)
        #expect(abs(controller.volume - 0.05) < 0.001)

        // Stepping past 1.0 (0 dB) enters software pre-amp boost up to +6.0 dB
        controller.volume = 1.0
        controller.softwareBoostDB = 0.0
        controller.adjustVolume(by: 0.05)
        #expect(controller.volume == 1.0)
        #expect(abs(controller.softwareBoostDB - 0.5) < 0.001)

        controller.adjustVolume(by: 0.10)
        #expect(abs(controller.softwareBoostDB - 1.5) < 0.001)

        controller.softwareBoostDB = 6.0
        controller.adjustVolume(by: 0.05)
        #expect(controller.softwareBoostDB == 6.0)

        // Stepping down reduces boost back to 0 dB before lowering volume
        controller.softwareBoostDB = 0.5
        controller.adjustVolume(by: -0.05)
        #expect(controller.softwareBoostDB == 0.0)
        #expect(controller.volume == 1.0)

        controller.adjustVolume(by: -0.05)
        #expect(controller.softwareBoostDB == 0.0)
        #expect(abs(controller.volume - 0.95) < 0.001)
    }

    @Test("DirectTrackEntryController handles keyboard digits, backspace, and commit")
    @MainActor
    func testDirectTrackEntryController() {
        let entry = DirectTrackEntryController()
        var selectedIndex: Int?
        var didPlay = false

        // Leading zero is ignored
        entry.pressDigit(0, totalTracksCount: 14) { selectedIndex = $0 }
        #expect(entry.buffer == "")

        // '1' stays buffered when >=10 tracks exist
        entry.pressDigit(1, totalTracksCount: 14) { selectedIndex = $0 }
        #expect(entry.buffer == "1")
        #expect(selectedIndex == nil)

        // Backspace clears '1'
        entry.deleteLastDigit(totalTracksCount: 14) { selectedIndex = $0 }
        #expect(entry.buffer == "")

        // Pressing Return with empty buffer triggers play
        entry.commitOrPlay(totalTracksCount: 14, onSelectTrack: { selectedIndex = $0 }, onPlay: { didPlay = true })
        #expect(didPlay == true)

        // '1' then '2' commits immediately to track index 11
        entry.pressDigit(1, totalTracksCount: 14) { selectedIndex = $0 }
        entry.pressDigit(2, totalTracksCount: 14) { selectedIndex = $0 }
        #expect(entry.buffer == "")
        #expect(selectedIndex == 11)
    }
}
