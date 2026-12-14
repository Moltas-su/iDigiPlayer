import Foundation
import CoreAudio

/// Result of attempting to match the default CoreAudio output device's nominal sample rate.
public struct CoreAudioRateMatchResult: Equatable, Sendable {
    public let deviceID: AudioDeviceID
    public let previousRate: Double
    public let appliedRate: Double
    public let didChangeHardwareRate: Bool

    public static let unchanged = CoreAudioRateMatchResult(
        deviceID: AudioDeviceID(kAudioObjectUnknown),
        previousRate: 0,
        appliedRate: 0,
        didChangeHardwareRate: false
    )
}

/// Manages automatic CoreAudio HAL sample-rate switching (`kAudioDevicePropertyNominalSampleRate`)
/// so external USB DACs and audio interfaces receive the track's native sample rate without
/// macOS mixer resampling.
public enum CoreAudioSampleRateController {

    public static let autoMatchPreferenceKey = "com.iDigiPlayer.matchOutputSampleRate"

    public static var isAutoMatchEnabled: Bool {
        if UserDefaults.standard.object(forKey: autoMatchPreferenceKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: autoMatchPreferenceKey)
    }

    /// Chooses the best hardware sample rate supported by the output device for `targetRate`.
    /// Prefers an exact match, then the smallest integer multiple (e.g. 44.1 -> 88.2 kHz),
    /// then the largest integer divisor (e.g. 192 -> 96 kHz), then same-family / nearest rate.
    public static func bestSupportedSampleRate(
        for targetRate: Double,
        supportedRanges: [AudioValueRange]
    ) -> Double? {
        guard targetRate.isFinite, targetRate > 0, !supportedRanges.isEmpty else {
            return nil
        }

        // 1. Exact match (discrete rate or within a continuous range).
        for range in supportedRanges {
            let low = min(range.mMinimum, range.mMaximum)
            let high = max(range.mMinimum, range.mMaximum)
            guard high > 0 else { continue }
            if targetRate >= low - 1.0 && targetRate <= high + 1.0 {
                return targetRate
            }
        }

        // Collect candidate discrete rates from the reported ranges.
        var candidates: [Double] = []
        candidates.reserveCapacity(supportedRanges.count * 2)
        for range in supportedRanges {
            if range.mMinimum > 0 { candidates.append(range.mMinimum) }
            if range.mMaximum > 0 && abs(range.mMaximum - range.mMinimum) > 1.0 {
                candidates.append(range.mMaximum)
            }
        }
        let uniqueCandidates = Array(Set(candidates.map { $0.rounded() })).sorted()
        guard !uniqueCandidates.isEmpty else { return nil }

        // 2. Smallest integer upsample multiple (e.g., 44.1 -> 88.2 or 176.4 kHz).
        let integerMultiples = uniqueCandidates.filter { candidate in
            guard candidate > targetRate + 1.0 else { return false }
            let ratio = candidate / targetRate
            return abs(ratio - ratio.rounded()) < 0.001
        }
        if let smallestMultiple = integerMultiples.first {
            return smallestMultiple
        }

        // 3. Largest integer divisor (e.g., 192 -> 96 kHz on a 96 kHz max DAC).
        let integerDivisors = uniqueCandidates.filter { candidate in
            guard candidate < targetRate - 1.0 else { return false }
            let ratio = targetRate / candidate
            return abs(ratio - ratio.rounded()) < 0.001
        }
        if let largestDivisor = integerDivisors.last {
            return largestDivisor
        }

        // 4. Same clock family (44.1 kHz family vs 48 kHz family), preferring highest <= target, else lowest > target.
        let targetIs441Family = Int(targetRate.rounded()) % 44_100 == 0
        let sameFamily = uniqueCandidates.filter { candidate in
            let r = Int(candidate.rounded())
            return targetIs441Family ? (r % 44_100 == 0) : (r % 48_000 == 0)
        }
        if !sameFamily.isEmpty {
            if let highestUnder = sameFamily.last(where: { $0 <= targetRate }) {
                return highestUnder
            }
            if let lowestOver = sameFamily.first {
                return lowestOver
            }
        }

        // 5. Fallback: highest supported rate <= targetRate, else nearest rate.
        if let highestUnder = uniqueCandidates.last(where: { $0 <= targetRate }) {
            return highestUnder
        }
        return uniqueCandidates.min { abs($0 - targetRate) < abs($1 - targetRate) }
    }

    public static func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != AudioDeviceID(kAudioObjectUnknown) else {
            return nil
        }
        return deviceID
    }

    public static func currentNominalSampleRate(of deviceID: AudioDeviceID) -> Double? {
        var rate: Double = 0
        var size = UInt32(MemoryLayout<Double>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate)
        guard status == noErr, rate.isFinite, rate > 0 else {
            return nil
        }
        return rate
    }

    public static func supportedNominalSampleRateRanges(of deviceID: AudioDeviceID) -> [AudioValueRange] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioValueRange>.stride
        guard count > 0 else { return [] }

        var ranges = [AudioValueRange](repeating: AudioValueRange(mMinimum: 0, mMaximum: 0), count: count)
        let status = ranges.withUnsafeMutableBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.baseAddress else { return kAudioHardwareUnspecifiedError }
            return AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, baseAddress)
        }
        guard status == noErr else { return [] }
        return ranges
    }

    /// Switches the default CoreAudio output device's nominal sample rate to match `requestedSampleRate`
    /// if supported and if automatic matching is enabled. Call from a background queue before configuring
    /// or restarting `AVAudioEngine`.
    @discardableResult
    public static func matchDefaultOutputDevice(to requestedSampleRate: Double) -> CoreAudioRateMatchResult {
        guard requestedSampleRate.isFinite, requestedSampleRate > 0 else {
            return .unchanged
        }
        guard let deviceID = defaultOutputDeviceID(),
              let currentRate = currentNominalSampleRate(of: deviceID) else {
            return .unchanged
        }
        guard isAutoMatchEnabled else {
            return CoreAudioRateMatchResult(
                deviceID: deviceID,
                previousRate: currentRate,
                appliedRate: currentRate,
                didChangeHardwareRate: false
            )
        }

        let ranges = supportedNominalSampleRateRanges(of: deviceID)
        let targetRate = bestSupportedSampleRate(for: requestedSampleRate, supportedRanges: ranges) ?? requestedSampleRate

        if abs(currentRate - targetRate) <= 1.0 {
            return CoreAudioRateMatchResult(
                deviceID: deviceID,
                previousRate: currentRate,
                appliedRate: currentRate,
                didChangeHardwareRate: false
            )
        }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var isSettable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(deviceID, &address, &isSettable) == noErr,
              isSettable.boolValue else {
            return CoreAudioRateMatchResult(
                deviceID: deviceID,
                previousRate: currentRate,
                appliedRate: currentRate,
                didChangeHardwareRate: false
            )
        }

        var rateToSet = targetRate
        let size = UInt32(MemoryLayout<Double>.size)
        let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &rateToSet)
        guard status == noErr else {
            #if DEBUG
            print("[CoreAudioSampleRate] Failed to set \(Int(targetRate)) Hz on device \(deviceID): OSStatus \(status)")
            #endif
            return CoreAudioRateMatchResult(
                deviceID: deviceID,
                previousRate: currentRate,
                appliedRate: currentRate,
                didChangeHardwareRate: false
            )
        }

        // USB Audio Class 2 DACs can take tens of milliseconds to lock their PLL clock.
        var settledRate = currentNominalSampleRate(of: deviceID) ?? currentRate
        for _ in 0..<24 {
            if abs(settledRate - targetRate) <= 1.0 {
                break
            }
            Thread.sleep(forTimeInterval: 0.015)
            settledRate = currentNominalSampleRate(of: deviceID) ?? settledRate
        }
        // Give AUHAL / coreaudiod a brief moment to propagate the physical stream format.
        Thread.sleep(forTimeInterval: 0.03)

        let finalRate = currentNominalSampleRate(of: deviceID) ?? targetRate
        #if DEBUG
        print("[CoreAudioSampleRate] Switched output device \(deviceID): \(Int(currentRate)) Hz -> \(Int(finalRate)) Hz (requested \(Int(requestedSampleRate)) Hz)")
        #endif
        return CoreAudioRateMatchResult(
            deviceID: deviceID,
            previousRate: currentRate,
            appliedRate: finalRate,
            didChangeHardwareRate: abs(finalRate - currentRate) > 1.0
        )
    }

    /// Async wrapper that performs CoreAudio property changes off `@MainActor`.
    public static func matchDefaultOutputDeviceAsync(to requestedSampleRate: Double) async -> CoreAudioRateMatchResult {
        await Task.detached(priority: .userInitiated) {
            matchDefaultOutputDevice(to: requestedSampleRate)
        }.value
    }
}
