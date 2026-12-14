//
//  CDTOCParser.swift
//  iDigiPlayer
//
//  Includes TOC parsing, Enhanced CD session handling, and MusicBrainz Disc ID calculation
//  adapted from CDPlayer (src/main/audio-cd.js):
//  Copyright (c) 2026 Kizarov3 — Licensed under the MIT License.
//

import Foundation
import CryptoKit

/// Represents a single entry in the CD Table of Contents.
public struct CDTOCTrackEntry: Equatable, Hashable, Sendable {
    public let trackNumber: Int
    public let sessionNumber: Int
    public let startSector: Int
    public let endSector: Int
    public let sectorCount: Int
    public let duration: TimeInterval
    public let hasPreEmphasis: Bool

    public init(
        trackNumber: Int,
        sessionNumber: Int,
        startSector: Int,
        endSector: Int,
        hasPreEmphasis: Bool
    ) {
        self.trackNumber = trackNumber
        self.sessionNumber = sessionNumber
        self.startSector = startSector
        self.endSector = max(startSector, endSector)
        self.sectorCount = max(0, endSector - startSector)
        // Red Book CD-DA specification: exactly 75 sectors (frames) per second (44,100 / 588)
        self.duration = Double(self.sectorCount) / 75.0
        self.hasPreEmphasis = hasPreEmphasis
    }
}

/// Parsed representation of an Audio CD's Table of Contents (`.TOC.plist`).
public struct CDTableOfContents: Equatable, Sendable {
    public static let sectorsPerSecond: Double = 75.0
    public static let bytesPerSector: Int = 2352
    public static let leadInSectors: Int = 150
    public static let enhancedCDMultiSessionGapSectors: Int = 11400

    public let firstTrack: Int
    public let lastTrack: Int
    public let leadoutSector: Int
    public let isEnhancedCD: Bool
    public let entries: [CDTOCTrackEntry]
    public let discID: String
    public let tocString: String

    public var totalDuration: TimeInterval {
        entries.reduce(0.0) { $0 + $1.duration }
    }

    public init(
        firstTrack: Int,
        lastTrack: Int,
        leadoutSector: Int,
        isEnhancedCD: Bool,
        entries: [CDTOCTrackEntry]
    ) {
        self.firstTrack = firstTrack
        self.lastTrack = lastTrack
        self.leadoutSector = leadoutSector
        self.isEnhancedCD = isEnhancedCD
        self.entries = entries

        // MusicBrainz offsets count from the 2-second (150-sector) pregap start.
        // Real macOS .TOC.plist stores P-MSF sectors where Track 1 is already >= 150 (00:02:00).
        // Synthetic or LBA-0 plists store Track 1 at < 150 and need +150 offset normalization.
        let needsLeadInOffset = (entries.first?.startSector ?? 150) < Self.leadInSectors
        let offsetDelta = needsLeadInOffset ? Self.leadInSectors : 0
        let normalizedLeadout = leadoutSector + offsetDelta
        let normalizedOffsets = entries.map { $0.startSector + offsetDelta }

        self.discID = Self.computeMusicBrainzDiscID(
            first: firstTrack,
            last: lastTrack,
            leadout: normalizedLeadout,
            offsets: normalizedOffsets
        )
        self.tocString = ([firstTrack, lastTrack, normalizedLeadout] + normalizedOffsets)
            .map(String.init)
            .joined(separator: "+")
    }

    /// Computes the MusicBrainz Disc ID (SHA-1 over uppercase hex TOC, Base64 adjusted with `.`, `_`, `-`).
    public static func computeMusicBrainzDiscID(
        first: Int,
        last: Int,
        leadout: Int,
        offsets: [Int]
    ) -> String {
        var text = String(format: "%02X%02X%08X", first, last, leadout)
        for i in 0..<99 {
            let offset = i < offsets.count ? offsets[i] : 0
            text += String(format: "%08X", offset)
        }
        let digest = Insecure.SHA1.hash(data: Data(text.utf8))
        let base64 = Data(digest).base64EncodedString()
        return base64
            .replacingOccurrences(of: "+", with: ".")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "-")
    }
}

/// Parses macOS `.TOC.plist` files and formats CD track metadata without optical drive laser seeks.
public enum CDTOCParser {

    /// Parses a macOS `.TOC.plist` file at the given URL.
    public static func parse(tocFileURL: URL) -> CDTableOfContents? {
        guard let data = try? Data(contentsOf: tocFileURL, options: [.mappedIfSafe]) else {
            return nil
        }
        return parse(data: data)
    }

    /// Parses raw `.TOC.plist` XML or binary plist data.
    public static func parse(data: Data) -> CDTableOfContents? {
        guard
            let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
            let sessions = plist["Sessions"] as? [[String: Any]],
            let firstSession = sessions.first,
            let rawTracks = firstSession["Track Array"] as? [[String: Any]],
            let sessionLeadout = firstSession["Leadout Block"] as? Int
        else {
            return nil
        }

        struct RawTrack {
            let point: Int
            let startBlock: Int
            let isData: Bool
            let preEmphasis: Bool
            let sessionNumber: Int
        }

        let parsedRaw: [RawTrack] = rawTracks.compactMap { dict in
            guard
                let point = dict["Point"] as? Int,
                let startBlock = dict["Start Block"] as? Int
            else {
                return nil
            }
            let isData = (dict["Data"] as? Bool) ?? false
            let preEmphasis = (dict["Pre-Emphasis Enabled"] as? Bool) ?? false
            let sessionNum = (dict["Session Number"] as? Int) ?? 1
            return RawTrack(
                point: point,
                startBlock: startBlock,
                isData: isData,
                preEmphasis: preEmphasis,
                sessionNumber: sessionNum
            )
        }

        let audioTracks = parsedRaw
            .filter { !$0.isData }
            .sorted { $0.point < $1.point }

        guard let firstAudio = audioTracks.first, let lastAudio = audioTracks.last else {
            return nil
        }

        // Check if this is an Enhanced CD (either multi-session or single-session with trailing data track)
        let trailingDataTrack = parsedRaw.first { $0.isData && $0.point > lastAudio.point }
        let hasSecondSession = sessions.count > 1
        let isEnhanced = trailingDataTrack != nil || hasSecondSession

        // In single-session mixed CDs where a data track follows audio tracks in Session 1,
        // the audio leadout sits 11,400 sectors before the data track start block.
        let effectiveLeadout: Int
        if let dataTrack = trailingDataTrack {
            effectiveLeadout = max(lastAudio.startBlock, dataTrack.startBlock - CDTableOfContents.enhancedCDMultiSessionGapSectors)
        } else {
            effectiveLeadout = sessionLeadout
        }

        var entries: [CDTOCTrackEntry] = []
        entries.reserveCapacity(audioTracks.count)

        for (index, track) in audioTracks.enumerated() {
            let nextSector = (index + 1 < audioTracks.count)
                ? audioTracks[index + 1].startBlock
                : effectiveLeadout
            let entry = CDTOCTrackEntry(
                trackNumber: track.point,
                sessionNumber: track.sessionNumber,
                startSector: track.startBlock,
                endSector: nextSector,
                hasPreEmphasis: track.preEmphasis
            )
            entries.append(entry)
        }

        return CDTableOfContents(
            firstTrack: firstAudio.point,
            lastTrack: lastAudio.point,
            leadoutSector: effectiveLeadout,
            isEnhancedCD: isEnhanced,
            entries: entries
        )
    }

    /// Extracts a 1-based track number from a filename such as `"1 Good Morning.aiff"` or `"Track 04.wav"`.
    public static func extractTrackNumber(from filename: String, fallback: Int) -> Int {
        let base = (filename as NSString).deletingPathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Match leading digits (e.g., "1 Good Morning", "01 - Intro")
        let scanner = Scanner(string: base)
        if let leading = scanner.scanInt(), leading > 0 {
            return leading
        }

        // Match "Track 01" or "Track 1"
        if let range = base.range(of: #"\d+"#, options: .regularExpression),
           let num = Int(base[range]), num > 0 {
            return num
        }

        return fallback
    }

    /// Cleans a raw CD track filename into a displayable song title.
    /// Examples:
    /// - `"1 Good Morning.aiff"` (track 1) -> `"Good Morning"`
    /// - `"02 - Champion.aiff"` (track 2) -> `"Champion"`
    /// - `"1 Audio Track.aiff"` (track 1) -> `"Audio Track 1"`
    public static func cleanTrackTitle(from filename: String, trackNumber: Int) -> String {
        let base = (filename as NSString).deletingPathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !base.isEmpty else {
            return "Track \(trackNumber)"
        }

        // Strip leading track number and separator (e.g., "1 ", "01 - ", "1. ")
        let pattern = #"^0*\#(trackNumber)(?:\s*[-._]\s*|\s+)"#
        if let range = base.range(of: pattern, options: .regularExpression) {
            let remainder = String(base[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !remainder.isEmpty {
                if remainder.caseInsensitiveCompare("Audio Track") == .orderedSame {
                    return "Track \(trackNumber)"
                }
                return remainder
            }
        }

        return base
    }
}
