import AppKit
import Foundation
import SwiftUI

public struct KeyboardModifiers: OptionSet, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let shift = KeyboardModifiers(rawValue: 1 << 0)
    public static let command = KeyboardModifiers(rawValue: 1 << 1)
    public static let option = KeyboardModifiers(rawValue: 1 << 2)
    public static let control = KeyboardModifiers(rawValue: 1 << 3)

    public init(nsFlags: NSEvent.ModifierFlags) {
        var result: KeyboardModifiers = []
        if nsFlags.contains(.shift) { result.insert(.shift) }
        if nsFlags.contains(.command) { result.insert(.command) }
        if nsFlags.contains(.option) { result.insert(.option) }
        if nsFlags.contains(.control) { result.insert(.control) }
        self = result
    }
}

public enum KeyboardCommand: Equatable, Sendable {
    case togglePlayPause
    case stop
    case nextTrack
    case previousTrack
    case scrub(seconds: TimeInterval)
    case adjustVolume(delta: Float)
    case toggleMute
    case directTrackDigit(Int)
    case commitDirectTrack
    case deleteDirectTrackDigit
    case cancelDirectTrack
}

public enum KeyboardControlMapper {
    public static let defaultScrubStep: TimeInterval = 5.0
    public static let coarseScrubStep: TimeInterval = 15.0
    public static let defaultVolumeStep: Float = 0.05
    public static let coarseVolumeStep: Float = 0.10

    // Standard macOS virtual key codes (HIToolbox/Events.h)
    private static let keyCodeReturn: UInt16 = 36
    private static let keyCodeSpace: UInt16 = 49
    private static let keyCodeDelete: UInt16 = 51
    private static let keyCodeEscape: UInt16 = 53
    private static let keyCodeKeypadEnter: UInt16 = 76
    private static let keyCodeLeftArrow: UInt16 = 123
    private static let keyCodeRightArrow: UInt16 = 124
    private static let keyCodeDownArrow: UInt16 = 125
    private static let keyCodeUpArrow: UInt16 = 126

    public static func map(
        keyCode: UInt16,
        charactersIgnoringModifiers: String?,
        modifiers: KeyboardModifiers,
        hasDirectEntry: Bool
    ) -> KeyboardCommand? {
        // Leave Command, Control, and Option shortcuts to macOS / Menu Bar CommandMenu.
        if modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.option) {
            return nil
        }

        let isShift = modifiers.contains(.shift)
        let scrubDelta = isShift ? coarseScrubStep : defaultScrubStep
        let volumeDelta = isShift ? coarseVolumeStep : defaultVolumeStep

        switch keyCode {
        case keyCodeSpace:
            return .togglePlayPause
        case keyCodeRightArrow:
            return .scrub(seconds: scrubDelta)
        case keyCodeLeftArrow:
            return .scrub(seconds: -scrubDelta)
        case keyCodeUpArrow:
            return .adjustVolume(delta: volumeDelta)
        case keyCodeDownArrow:
            return .adjustVolume(delta: -volumeDelta)
        case keyCodeReturn, keyCodeKeypadEnter:
            return .commitDirectTrack
        case keyCodeDelete:
            return hasDirectEntry ? .deleteDirectTrackDigit : nil
        case keyCodeEscape:
            return hasDirectEntry ? .cancelDirectTrack : nil
        default:
            break
        }

        guard let chars = charactersIgnoringModifiers?.lowercased(), chars.count == 1 else {
            return nil
        }

        switch chars {
        case " ":
            return .togglePlayPause
        case "s":
            return .stop
        case "n", "]":
            return .nextTrack
        case "b", "[":
            return .previousTrack
        case "m":
            return .toggleMute
        case "=", "+":
            return .adjustVolume(delta: volumeDelta)
        case "-":
            return .adjustVolume(delta: -volumeDelta)
        default:
            if let digit = Int(chars), (0...9).contains(digit) {
                return .directTrackDigit(digit)
            }
            return nil
        }
    }
}

/// Coordinates direct numeric track entry across both the hardware keypad and keyboard.
@MainActor
public final class DirectTrackEntryController: ObservableObject {
    @Published public var buffer: String = ""
    private var commitTask: Task<Void, Never>?

    public init() {}

    public func clear() {
        commitTask?.cancel()
        commitTask = nil
        buffer = ""
    }

    public func pressDigit(
        _ digit: Int,
        totalTracksCount: Int,
        onSelectTrack: @escaping (Int) -> Void
    ) {
        guard (0...9).contains(digit) else { return }
        commitTask?.cancel()
        commitTask = nil

        // Red Book CD tracks start at 1
        if buffer.isEmpty && digit == 0 {
            return
        }

        let newBuffer = buffer + "\(digit)"
        buffer = newBuffer

        if let trackNum = Int(newBuffer),
           shouldCommitImmediately(buffer: newBuffer, trackNumber: trackNum, totalTracksCount: totalTracksCount) {
            commitTrackNumber(trackNum, totalTracksCount: totalTracksCount, onSelectTrack: onSelectTrack)
            return
        }

        scheduleAutoCommit(totalTracksCount: totalTracksCount, onSelectTrack: onSelectTrack)
    }

    public func deleteLastDigit(
        totalTracksCount: Int,
        onSelectTrack: @escaping (Int) -> Void
    ) {
        guard !buffer.isEmpty else { return }
        commitTask?.cancel()
        commitTask = nil
        buffer.removeLast()
        if !buffer.isEmpty {
            scheduleAutoCommit(totalTracksCount: totalTracksCount, onSelectTrack: onSelectTrack)
        }
    }

    public func commitOrPlay(
        totalTracksCount: Int,
        onSelectTrack: (Int) -> Void,
        onPlay: () -> Void
    ) {
        if !buffer.isEmpty, let trackNum = Int(buffer) {
            commitTrackNumber(trackNum, totalTracksCount: totalTracksCount, onSelectTrack: onSelectTrack)
        } else {
            onPlay()
        }
    }

    private func shouldCommitImmediately(buffer: String, trackNumber: Int, totalTracksCount: Int) -> Bool {
        buffer.count >= 2 || (totalTracksCount > 0 && trackNumber * 10 > totalTracksCount)
    }

    private func scheduleAutoCommit(
        totalTracksCount: Int,
        onSelectTrack: @escaping (Int) -> Void
    ) {
        commitTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            if let num = Int(self.buffer) {
                self.commitTrackNumber(num, totalTracksCount: totalTracksCount, onSelectTrack: onSelectTrack)
            } else {
                self.buffer = ""
            }
        }
    }

    private func commitTrackNumber(
        _ trackNum: Int,
        totalTracksCount: Int,
        onSelectTrack: (Int) -> Void
    ) {
        commitTask?.cancel()
        commitTask = nil
        buffer = ""

        guard trackNum >= 1 && trackNum <= totalTracksCount else { return }
        onSelectTrack(trackNum - 1)
    }
}

/// Installs an AppKit local keyDown monitor scoped to the player's main window.
@MainActor
public final class KeyboardControlMonitor: ObservableObject {
    private var monitor: Any?
    private weak var targetWindow: NSWindow?
    private var handler: ((KeyboardCommand) -> Void)?
    private var hasDirectEntryProvider: (() -> Bool)?

    public init() {}

    isolated deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    public func start(
        window: NSWindow,
        hasDirectEntry: @escaping () -> Bool,
        onCommand: @escaping (KeyboardCommand) -> Void
    ) {
        self.targetWindow = window
        self.hasDirectEntryProvider = hasDirectEntry
        self.handler = onCommand

        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event)
        }
    }

    public func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        handler = nil
        hasDirectEntryProvider = nil
        targetWindow = nil
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard NSApp.modalWindow == nil,
              let keyWindow = NSApp.keyWindow,
              let targetWindow,
              keyWindow === targetWindow,
              !(keyWindow.firstResponder is NSText) else {
            return event
        }

        let modifiers = KeyboardModifiers(nsFlags: event.modifierFlags)
        let hasEntry = hasDirectEntryProvider?() ?? false

        guard let command = KeyboardControlMapper.map(
            keyCode: event.keyCode,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            modifiers: modifiers,
            hasDirectEntry: hasEntry
        ) else {
            return event
        }

        handler?(command)
        return nil
    }
}

/// Captures the hosting `NSWindow` for a SwiftUI view hierarchy without altering layout or hit testing.
struct WindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow?) -> Void

    func makeNSView(context: Context) -> WindowObserverNSView {
        let view = WindowObserverNSView()
        view.onResolve = onResolve
        return view
    }

    func updateNSView(_ nsView: WindowObserverNSView, context: Context) {
        nsView.onResolve = onResolve
    }

    final class WindowObserverNSView: NSView {
        var onResolve: ((NSWindow?) -> Void)?
        private weak var lastReportedWindow: NSWindow?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let currentWindow = window
            guard currentWindow !== lastReportedWindow else { return }
            lastReportedWindow = currentWindow
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onResolve?(self.window)
            }
        }
    }
}
