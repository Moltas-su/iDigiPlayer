import Accelerate
//
//  CDPCMStreamDecoder.swift
//  iDigiPlayer
//
//  Includes AIFF / AIFF-C (COMM, SSND, 80-bit IEEE 754 extended float) and WAV header parsing
//  adapted from CDPlayer (src/main/decoders/aiff.js):
//  Copyright (c) 2026 Kizarov3 — Licensed under the MIT License.
//

import Foundation
import AVFoundation
import Darwin

/// Low-level, zero-seek PCM stream reader optimized for macOS `cddafs` optical CD tracks
/// (`FORM/AIFC` `sowt` 16-bit little-endian stereo at 44.1 kHz, as well as standard AIFF and WAV).
///
/// Using POSIX `open` + `pread` avoids `AudioFileOpenURL`'s Carbon `FileIDTreeGetVRefNumForDevice`
/// lookups and prevents `AudioFileOpenURL` from seeking the physical optical laser head to the end
/// of the track on open.
public final class CDPCMStreamDecoder: @unchecked Sendable {

    private enum PCMEncoding {
        case int16LittleEndian // macOS cddafs AIFC 'sowt' and standard WAV
        case int16BigEndian    // Standard AIFF 'NONE' / 'twos'
        case int24LittleEndian
        case int24BigEndian
    }

    private struct DirectPCMHeader {
        let encoding: PCMEncoding
        let channels: Int
        let sampleRate: Double
        let bytesPerFrame: Int
        let totalFrames: Int64
        let dataStartOffset: Int64
    }

    private var fileDescriptor: Int32 = -1
    private var directHeader: DirectPCMHeader?
    private let lock = NSLock()

    public let sampleRate: Double
    public let channels: Int
    public let totalFrames: Int64
    public let outputFormat: AVAudioFormat

    public var duration: TimeInterval {
        sampleRate > 0 ? Double(totalFrames) / sampleRate : 0.0
    }

    public init(url: URL) throws {
        // Attempt direct POSIX header parse (zero end-of-file seek, ideal for optical CDs)
        let fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else {
            throw NSError(domain: "iDigiPlayer.PCMDecoder", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Unable to open audio file at \(url.lastPathComponent)."])
        }

        // Bypass kernel VFS unified buffer cache so optical reads are never skewed by kernel page caching
        _ = fcntl(fd, F_NOCACHE, 1)
        _ = fcntl(fd, F_RDAHEAD, 0)

        guard let header = Self.parseHeader(fd: fd),
              let format = AVAudioFormat(standardFormatWithSampleRate: header.sampleRate, channels: AVAudioChannelCount(header.channels))
        else {
            Darwin.close(fd)
            throw NSError(domain: "iDigiPlayer.PCMDecoder", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Unable to read a supported PCM audio header."])
        }

        self.fileDescriptor = fd
        self.directHeader = header
        self.sampleRate = header.sampleRate
        self.channels = header.channels
        self.totalFrames = header.totalFrames
        self.outputFormat = format
    }

    deinit {
        close()
    }

    /// Immediately closes the underlying file descriptor so the optical volume is never locked during eject.
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if fileDescriptor >= 0 {
            Darwin.close(fileDescriptor)
            fileDescriptor = -1
        }
    }

    /// Reads `frameCount` frames starting at `startFrame` into a newly allocated `AVAudioPCMBuffer`.
    public func readBuffer(startFrame: Int64, frameCount: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
        lock.lock()
        defer { lock.unlock() }

        guard startFrame < totalFrames else {
            return nil
        }

        let framesToRead = Int(min(Int64(frameCount), totalFrames - startFrame))
        guard framesToRead > 0 else {
            return nil
        }

        guard let header = directHeader, fileDescriptor >= 0 else {
            return nil
        }
        let byteCount = framesToRead * header.bytesPerFrame
        let byteOffset = off_t(header.dataStartOffset + startFrame * Int64(header.bytesPerFrame))

        var rawBytes = [UInt8](repeating: 0, count: byteCount)
        var totalBytesRead = 0

        while totalBytesRead < byteCount {
            let n = rawBytes.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.pread(
                    fileDescriptor,
                    base.advanced(by: totalBytesRead),
                    byteCount - totalBytesRead,
                    byteOffset + off_t(totalBytesRead)
                )
            }
            if n <= 0 {
                break
            }
            totalBytesRead += n
        }

        let actualFrames = totalBytesRead / header.bytesPerFrame
        guard actualFrames > 0,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(actualFrames)),
              let channelData = pcmBuffer.floatChannelData
        else {
            return nil
        }

        pcmBuffer.frameLength = AVAudioFrameCount(actualFrames)
        Self.decodeSamples(
            rawBytes: rawBytes,
            frameCount: actualFrames,
            header: header,
            channelData: channelData
        )
        return pcmBuffer
    }

    /// Reads `frameCount` frames starting at `startFrame` as compact 16-bit signed little-endian stereo PCM
    /// (`4` bytes per stereo frame: `[L_lo, L_hi, R_lo, R_hi]`).
    /// For native macOS `cddafs` (`AIFC` `sowt` 16-bit 44.1 kHz stereo), this performs a direct zero-conversion
    /// `pread` straight from the kernel buffer into `Data`.
    public func readRawInt16LEStereoData(startFrame: Int64, frameCount: Int) throws -> (data: Data, framesRead: Int)? {
        lock.lock()

        guard startFrame < totalFrames else {
            lock.unlock()
            return nil
        }

        let framesToRead = Int(min(Int64(frameCount), totalFrames - startFrame))
        guard framesToRead > 0 else {
            lock.unlock()
            return nil
        }

        if let header = directHeader,
           case .int16LittleEndian = header.encoding,
           header.channels == 2,
           header.bytesPerFrame == 4 {
            guard fileDescriptor >= 0 else {
                lock.unlock()
                return nil
            }
            let byteCount = framesToRead * 4
            let byteOffset = off_t(header.dataStartOffset + startFrame * 4)

            var data = Data(count: byteCount)
            var totalBytesRead = 0

            data.withUnsafeMutableBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                while totalBytesRead < byteCount {
                    let n = Darwin.pread(
                        fileDescriptor,
                        base.advanced(by: totalBytesRead),
                        byteCount - totalBytesRead,
                        byteOffset + off_t(totalBytesRead)
                    )
                    if n <= 0 { break }
                    totalBytesRead += n
                }
            }
            lock.unlock()

            let actualFrames = totalBytesRead / 4
            guard actualFrames > 0 else { return nil }
            if actualFrames * 4 < data.count {
                data.removeSubrange((actualFrames * 4)..<data.count)
            }
            return (data, actualFrames)
        }

        lock.unlock()

        // Fallback path for big-endian AIFF, 24-bit WAV, mono, etc.:
        guard let floatBuffer = try readBuffer(startFrame: startFrame, frameCount: AVAudioFrameCount(framesToRead)),
              let channelData = floatBuffer.floatChannelData
        else {
            return nil
        }

        let actualFrames = Int(floatBuffer.frameLength)
        guard actualFrames > 0 else { return nil }

        let chCount = Int(floatBuffer.format.channelCount)
        let leftPtr = channelData[0]
        let rightPtr = chCount > 1 ? channelData[1] : channelData[0]

        var outData = Data(count: actualFrames * 4)
        outData.withUnsafeMutableBytes { rawPtr in
            guard let int16Ptr = rawPtr.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
            for i in 0..<actualFrames {
                let lClamped = max(-1.0, min(1.0, leftPtr[i]))
                let rClamped = max(-1.0, min(1.0, rightPtr[i]))
                int16Ptr[i &* 2] = Int16(lClamped * 32767.0).littleEndian
                int16Ptr[i &* 2 &+ 1] = Int16(rClamped * 32767.0).littleEndian
            }
        }
        return (outData, actualFrames)
    }

    /// Converts a slice of 16-bit little-endian stereo PCM `Data` (`4` bytes/frame) into a Float32 `AVAudioPCMBuffer`.
    public static func makePCMBuffer(
        fromInt16LEStereoData data: Data,
        frameOffset: Int = 0,
        frameCount: Int,
        outputFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let totalFramesInData = data.count / 4
        guard frameOffset >= 0, frameOffset < totalFramesInData else { return nil }
        let actualFrames = min(frameCount, totalFramesInData - frameOffset)
        guard actualFrames > 0,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(actualFrames)),
              let channelData = pcmBuffer.floatChannelData
        else {
            return nil
        }

        pcmBuffer.frameLength = AVAudioFrameCount(actualFrames)
        let left = channelData[0]
        let right = outputFormat.channelCount > 1 ? channelData[1] : channelData[0]
        let scale: Float = 1.0 / 32768.0

        data.withUnsafeBytes { rawPtr in
            guard let base = rawPtr.baseAddress else { return }
            let samples = base.advanced(by: frameOffset * 4).assumingMemoryBound(to: Int16.self)
            var multiplier = scale
            vDSP_vflt16(samples, 2, left, 1, vDSP_Length(actualFrames))
            vDSP_vsmul(left, 1, &multiplier, left, 1, vDSP_Length(actualFrames))
            vDSP_vflt16(samples.advanced(by: 1), 2, right, 1, vDSP_Length(actualFrames))
            vDSP_vsmul(right, 1, &multiplier, right, 1, vDSP_Length(actualFrames))
        }
        return pcmBuffer
    }

    /// Fast static helper to read track duration from the first 4 KB without seeking the drive.
    public static func inspectFastDuration(of url: URL) -> TimeInterval? {
        let fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        _ = fcntl(fd, F_NOCACHE, 1)
        defer { Darwin.close(fd) }

        if let header = parseHeader(fd: fd), header.sampleRate > 0 {
            return Double(header.totalFrames) / header.sampleRate
        }
        return nil
    }

    // MARK: - Container Header Parsing (AIFF / AIFC / WAV)

    private static func parseHeader(fd: Int32) -> DirectPCMHeader? {
        var buf = [UInt8](repeating: 0, count: 4096)
        let bytesRead = Darwin.pread(fd, &buf, buf.count, 0)
        guard bytesRead >= 44 else { return nil }

        var st = Darwin.stat()
        let fileSize: Int64 = (Darwin.fstat(fd, &st) == 0 && st.st_size > 0) ? Int64(st.st_size) : 0

        let magic = fourCC(buf, 0)
        if magic == "FORM" {
            return parseIFFHeader(buf: buf, bytesRead: bytesRead, fileSize: fileSize)
        } else if magic == "RIFF" {
            return parseWAVHeader(buf: buf, bytesRead: bytesRead, fileSize: fileSize)
        }
        return nil
    }

    private static func parseIFFHeader(buf: [UInt8], bytesRead: Int, fileSize: Int64) -> DirectPCMHeader? {
        let formType = fourCC(buf, 8)
        guard formType == "AIFF" || formType == "AIFC" else { return nil }

        var channels: Int = 0
        var totalFrames: Int64 = 0
        var bitsPerSample: Int = 0
        var sampleRate: Double = 0
        var compression: String = "NONE"
        var dataStartOffset: Int64?

        var pos = 12
        while pos + 8 <= bytesRead {
            let chunkID = fourCC(buf, pos)
            let chunkSize = Int(readUInt32BE(buf, pos + 4))
            let body = pos + 8

            if chunkID == "COMM", body + 18 <= bytesRead {
                channels = Int(readUInt16BE(buf, body))
                totalFrames = Int64(readUInt32BE(buf, body + 2))
                bitsPerSample = Int(readUInt16BE(buf, body + 6))
                sampleRate = readExtended80BitFloat(buf, body + 8)
                if formType == "AIFC" && chunkSize >= 22 && body + 22 <= bytesRead {
                    compression = fourCC(buf, body + 18)
                } else {
                    compression = "NONE"
                }
            } else if chunkID == "SSND", body + 8 <= bytesRead {
                let ssndOffset = Int64(readUInt32BE(buf, body))
                dataStartOffset = Int64(body + 8) + ssndOffset
                // SSND is typically the last/main payload chunk; once we have COMM and SSND we are done
                if channels > 0 {
                    break
                }
            }

            if chunkSize < 0 { break }
            pos = body + chunkSize + (chunkSize & 1)
        }

        guard
            let startOffset = dataStartOffset,
            channels >= 1 && channels <= 2,
            sampleRate > 0
        else {
            return nil
        }

        let encoding: PCMEncoding
        let bytesPerSample: Int
        switch (compression, bitsPerSample) {
        case ("sowt", 16):
            encoding = .int16LittleEndian
            bytesPerSample = 2
        case ("NONE", 16), ("twos", 16):
            encoding = .int16BigEndian
            bytesPerSample = 2
        case ("sowt", 24):
            encoding = .int24LittleEndian
            bytesPerSample = 3
        case ("NONE", 24), ("twos", 24):
            encoding = .int24BigEndian
            bytesPerSample = 3
        default:
            return nil
        }

        let bytesPerFrame = channels * bytesPerSample
        if fileSize > startOffset && bytesPerFrame > 0 {
            let maxFramesInFile = (fileSize - startOffset) / Int64(bytesPerFrame)
            if totalFrames <= 0 || totalFrames > maxFramesInFile {
                totalFrames = maxFramesInFile
            }
        }

        guard totalFrames > 0 else { return nil }

        return DirectPCMHeader(
            encoding: encoding,
            channels: channels,
            sampleRate: sampleRate,
            bytesPerFrame: bytesPerFrame,
            totalFrames: totalFrames,
            dataStartOffset: startOffset
        )
    }

    private static func parseWAVHeader(buf: [UInt8], bytesRead: Int, fileSize: Int64) -> DirectPCMHeader? {
        guard fourCC(buf, 8) == "WAVE" else { return nil }

        var audioFormat: UInt16 = 0
        var channels: Int = 0
        var sampleRate: Double = 0
        var bitsPerSample: Int = 0
        var dataStartOffset: Int64?
        var dataChunkSize: Int64 = 0

        var pos = 12
        while pos + 8 <= bytesRead {
            let chunkID = fourCC(buf, pos)
            let chunkSize = Int(readUInt32LE(buf, pos + 4))
            let body = pos + 8

            if chunkID == "fmt ", body + 16 <= bytesRead {
                audioFormat = readUInt16LE(buf, body)
                channels = Int(readUInt16LE(buf, body + 2))
                sampleRate = Double(readUInt32LE(buf, body + 4))
                bitsPerSample = Int(readUInt16LE(buf, body + 14))
            } else if chunkID == "data" {
                dataStartOffset = Int64(body)
                dataChunkSize = Int64(chunkSize)
                if channels > 0 {
                    break
                }
            }

            if chunkSize < 0 { break }
            pos = body + chunkSize + (chunkSize & 1)
        }

        guard
            audioFormat == 1, // Linear PCM
            let startOffset = dataStartOffset,
            channels >= 1 && channels <= 2,
            sampleRate > 0
        else {
            return nil
        }

        let encoding: PCMEncoding
        let bytesPerSample: Int
        switch bitsPerSample {
        case 16:
            encoding = .int16LittleEndian
            bytesPerSample = 2
        case 24:
            encoding = .int24LittleEndian
            bytesPerSample = 3
        default:
            return nil
        }

        let bytesPerFrame = channels * bytesPerSample
        let availableBytes = fileSize > startOffset ? min(dataChunkSize, fileSize - startOffset) : dataChunkSize
        let totalFrames = availableBytes / Int64(bytesPerFrame)
        guard totalFrames > 0 else { return nil }

        return DirectPCMHeader(
            encoding: encoding,
            channels: channels,
            sampleRate: sampleRate,
            bytesPerFrame: bytesPerFrame,
            totalFrames: totalFrames,
            dataStartOffset: startOffset
        )
    }

    // MARK: - Sample Decoding

    private static func decodeSamples(
        rawBytes: [UInt8],
        frameCount: Int,
        header: DirectPCMHeader,
        channelData: UnsafePointer<UnsafeMutablePointer<Float>>
    ) {
        let scale16: Float = 1.0 / 32768.0
        let scale24: Float = 1.0 / 8388608.0
        let chCount = header.channels

        rawBytes.withUnsafeBytes { rawPtr in
            guard let base = rawPtr.baseAddress else { return }

            switch header.encoding {
            case .int16LittleEndian:
                let samples = base.assumingMemoryBound(to: Int16.self)
                var multiplier = scale16
                for channel in 0..<chCount {
                    let output = channelData[channel]
                    vDSP_vflt16(samples.advanced(by: channel), vDSP_Stride(chCount), output, 1, vDSP_Length(frameCount))
                    vDSP_vsmul(output, 1, &multiplier, output, 1, vDSP_Length(frameCount))
                }

            case .int16BigEndian:
                let samples = base.assumingMemoryBound(to: Int16.self)
                if chCount == 2 {
                    let left = channelData[0]
                    let right = channelData[1]
                    for i in 0..<frameCount {
                        left[i] = Float(Int16(bigEndian: samples[i &* 2])) * scale16
                        right[i] = Float(Int16(bigEndian: samples[i &* 2 &+ 1])) * scale16
                    }
                } else {
                    let mono = channelData[0]
                    for i in 0..<frameCount {
                        mono[i] = Float(Int16(bigEndian: samples[i])) * scale16
                    }
                }

            case .int24LittleEndian:
                let bytes = base.assumingMemoryBound(to: UInt8.self)
                for ch in 0..<chCount {
                    let out = channelData[ch]
                    for i in 0..<frameCount {
                        let offset = (i * chCount + ch) * 3
                        let b0 = Int32(bytes[offset])
                        let b1 = Int32(bytes[offset + 1]) << 8
                        let b2 = Int32(Int8(bitPattern: bytes[offset + 2])) << 16
                        out[i] = Float(b0 | b1 | b2) * scale24
                    }
                }

            case .int24BigEndian:
                let bytes = base.assumingMemoryBound(to: UInt8.self)
                for ch in 0..<chCount {
                    let out = channelData[ch]
                    for i in 0..<frameCount {
                        let offset = (i * chCount + ch) * 3
                        let b0 = Int32(Int8(bitPattern: bytes[offset])) << 16
                        let b1 = Int32(bytes[offset + 1]) << 8
                        let b2 = Int32(bytes[offset + 2])
                        out[i] = Float(b0 | b1 | b2) * scale24
                    }
                }
            }
        }
    }

    // MARK: - Binary Helpers

    private static func fourCC(_ buf: [UInt8], _ offset: Int) -> String {
        guard offset + 4 <= buf.count else { return "" }
        return String(bytes: buf[offset..<(offset + 4)], encoding: .ascii) ?? ""
    }

    private static func readUInt16BE(_ buf: [UInt8], _ offset: Int) -> UInt16 {
        (UInt16(buf[offset]) << 8) | UInt16(buf[offset + 1])
    }

    private static func readUInt32BE(_ buf: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(buf[offset]) << 24)
            | (UInt32(buf[offset + 1]) << 16)
            | (UInt32(buf[offset + 2]) << 8)
            | UInt32(buf[offset + 3])
    }

    private static func readUInt16LE(_ buf: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(buf[offset]) | (UInt16(buf[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ buf: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(buf[offset])
            | (UInt32(buf[offset + 1]) << 8)
            | (UInt32(buf[offset + 2]) << 16)
            | (UInt32(buf[offset + 3]) << 24)
    }

    /// 80-bit IEEE 754 extended precision float used in AIFF COMM sampleRate field.
    /// Adapted from CDPlayer (src/main/decoders/aiff.js) under MIT License.
    public static func readExtended80BitFloat(_ buf: [UInt8], _ offset: Int) -> Double {
        guard offset + 10 <= buf.count else { return 0 }
        let exponent = Int(readUInt16BE(buf, offset) & 0x7FFF)
        let sign: Double = (buf[offset] & 0x80) != 0 ? -1.0 : 1.0
        let hi = Double(readUInt32BE(buf, offset + 2))
        let lo = Double(readUInt32BE(buf, offset + 6))
        if exponent == 0 && hi == 0 && lo == 0 {
            return 0.0
        }
        let mantissa = hi * 4294967296.0 + lo
        return sign * scalbn(mantissa, exponent - 16383 - 63)
    }
}
