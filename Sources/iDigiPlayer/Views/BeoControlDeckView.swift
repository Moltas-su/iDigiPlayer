// Integrated lower aluminum control wing: smoked visor and tactile four-column matrix.

import SwiftUI

public struct BeoControlDeckView: View, Equatable {
    private let entrySnapshot: String
    @Binding public var directEntryBuffer: String
    public let totalTracksCount: Int
    public let playbackState: PlaybackState
    public let engineMode: OpticalEngineMode
    public let isEjecting: Bool
    public let isDriveSpunDown: Bool
    public let driveSpeedX: Double
    public let ramCacheProgress: Double
    public let ramBytesAllocated: Int64
    public let illumination: Double
    public let isChristmasTheme: Bool

    public let onSelectTrack: (Int) -> Void
    public let onPrevious: () -> Void
    public let onPlay: () -> Void
    public let onPause: () -> Void
    public let onStop: () -> Void
    public let onNext: () -> Void
    public let onLoad: () -> Void
    public let onEject: () -> Void
    public let onCycleMode: () -> Void
    public let onDigitPress: ((Int) -> Void)?
    public let onClearDirectEntry: (() -> Void)?

    @State private var commitTask: Task<Void, Never>? = nil

    public init(
        directEntryBuffer: Binding<String>,
        totalTracksCount: Int,
        playbackState: PlaybackState,
        engineMode: OpticalEngineMode,
        isEjecting: Bool,
        isDriveSpunDown: Bool,
        driveSpeedX: Double,
        ramCacheProgress: Double = 0.0,
        ramBytesAllocated: Int64 = 0,
        illumination: Double,
        isChristmasTheme: Bool = false,
        onSelectTrack: @escaping (Int) -> Void,
        onPrevious: @escaping () -> Void,
        onPlay: @escaping () -> Void,
        onPause: @escaping () -> Void,
        onStop: @escaping () -> Void,
        onNext: @escaping () -> Void,
        onLoad: @escaping () -> Void,
        onEject: @escaping () -> Void,
        onCycleMode: @escaping () -> Void,
        onDigitPress: ((Int) -> Void)? = nil,
        onClearDirectEntry: (() -> Void)? = nil
    ) {
        self.entrySnapshot = directEntryBuffer.wrappedValue
        self._directEntryBuffer = directEntryBuffer
        self.totalTracksCount = totalTracksCount
        self.playbackState = playbackState
        self.engineMode = engineMode
        self.isEjecting = isEjecting
        self.isDriveSpunDown = isDriveSpunDown
        self.driveSpeedX = driveSpeedX
        self.ramCacheProgress = ramCacheProgress
        self.ramBytesAllocated = ramBytesAllocated
        self.illumination = illumination
        self.isChristmasTheme = isChristmasTheme
        self.onSelectTrack = onSelectTrack
        self.onPrevious = onPrevious
        self.onPlay = onPlay
        self.onPause = onPause
        self.onStop = onStop
        self.onNext = onNext
        self.onLoad = onLoad
        self.onEject = onEject
        self.onCycleMode = onCycleMode
        self.onDigitPress = onDigitPress
        self.onClearDirectEntry = onClearDirectEntry
    }

    // Actions retain the same controller/drive owners; source changes reset identity in ContentView.
    nonisolated public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entrySnapshot == rhs.entrySnapshot && lhs.totalTracksCount == rhs.totalTracksCount &&
        lhs.playbackState == rhs.playbackState && lhs.engineMode == rhs.engineMode &&
        lhs.isEjecting == rhs.isEjecting && lhs.isDriveSpunDown == rhs.isDriveSpunDown &&
        lhs.driveSpeedX == rhs.driveSpeedX &&
        abs(lhs.ramCacheProgress - rhs.ramCacheProgress) < 0.005 &&
        lhs.ramBytesAllocated == rhs.ramBytesAllocated &&
        lhs.illumination == rhs.illumination &&
        lhs.isChristmasTheme == rhs.isChristmasTheme
    }

    public var body: some View {
        VStack(spacing: 8) {
            glassStatusStripView

            ControlKeypadView(totalTracksCount: totalTracksCount, playbackState: playbackState,
                              engineMode: engineMode, isEjecting: isEjecting,
                              entryIsEmpty: directEntryBuffer.isEmpty,
                              handleDigitPress: handleDigitPress, handlePlayOrCommit: handlePlayOrCommit,
                              onPrevious: onPrevious, onPause: onPause, onStop: onStop,
                              onNext: onNext, onLoad: onLoad, onEject: onEject, onCycleMode: onCycleMode)
                .equatable()
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .top) {
            let spill = isChristmasTheme ? HiFiColors.christmasBayReflection : HiFiColors.amberReflection
            LinearGradient(colors: [spill.opacity(0.14 * illumination), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 90)
                .allowsHitTesting(false)
        }
        .onDisappear(perform: clearDirectEntry)
        .onChange(of: totalTracksCount) { _, _ in
            clearDirectEntry()
        }

    }

    // MARK: - Dark-Glass Status Header Bar

    private var glassStatusStripView: some View {
        HStack {
            // Standby / Play LED Indicator
            HStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(ledColor)
                        .frame(width: 7, height: 7)

                    RadialGradient(colors: [ledColor.opacity(0.35), .clear],
                                   center: .center, startRadius: 0, endRadius: 12)
                        .frame(width: 24, height: 24)
                        .allowsHitTesting(false)
                }
                .frame(width: 13, height: 13)

                Text(ledStatusLabel)
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(white: 0.75))
                    .tracking(0.8)
            }

            Spacer(minLength: 4)
            Text(visorText)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(directEntryBuffer.isEmpty ? HiFiColors.ledGreen : HiFiColors.amberGlowSoft)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 4)

            // Classic Compact Disc Digital Audio Logo
            CompactDiscDigitalAudioLogo(tint: Color(white: 0.78))
                .frame(width: 42, height: 20)
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(
            ZStack {
                Color(red: 14/255, green: 16/255, blue: 18/255)

                // Top specular highlight reflection
                VStack {
                    LinearGradient(
                        colors: [Color.white.opacity(0.18), Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 7)
                    .allowsHitTesting(false)
                    Spacer()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 3.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 3.5)
                .stroke(LinearGradient(colors: [.black.opacity(0.8), .white.opacity(0.55)],
                                       startPoint: .top, endPoint: .bottom), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    // MARK: - Button Helpers

    private var modeShortTitle: String {
        switch engineMode {
        case .standard: return "STD"
        case .hiFi: return "HI-FI"
        case .ultraHiFi: return "ULTRA"
        }
    }

    private var visorText: String {
        if !directEntryBuffer.isEmpty { return "GOTO TRK \(directEntryBuffer)_" }
        if totalTracksCount == 0 { return "NO DISC" }
        let pct = Int((min(1.0, max(0.0, ramCacheProgress)) * 100.0).rounded())
        if ramBytesAllocated > 0 {
            let mb = Double(ramBytesAllocated) / (1024.0 * 1024.0)
            return String(format: "RAM %d%% (%.0f MB)", pct, mb)
        }
        if engineMode == .standard {
            return "RAM 0% (LIVE)"
        }
        return "RAM \(pct)%"
    }

    private var ledColor: Color {
        switch playbackState {
        case .playing: return Color.green
        case .paused: return Color.red
        case .stopped: return Color.red
        }
    }

    private var ledStatusLabel: String {
        switch playbackState {
        case .playing: return "PLAYING"
        case .paused: return "PAUSED"
        case .stopped: return "STANDBY"
        }
    }

    // MARK: - Numeric Direct-Track Entry Logic

    private func clearDirectEntry() {
        commitTask?.cancel()
        commitTask = nil
        if let onClearDirectEntry {
            onClearDirectEntry()
        } else {
            directEntryBuffer = ""
        }
    }

    private func handleDigitPress(_ digit: Int) {
        if let onDigitPress {
            onDigitPress(digit)
            return
        }

        commitTask?.cancel()
        commitTask = nil

        // If currently empty and user pressed 0: Red Book CD tracks start at 1
        if directEntryBuffer.isEmpty && digit == 0 {
            return
        }

        let newBuffer = directEntryBuffer + "\(digit)"
        directEntryBuffer = newBuffer

        if let trackNum = Int(newBuffer) {
            // Immediate commit condition:
            // 1. Two digits entered (e.g. "12")
            // 2. Or single digit multiplied by 10 exceeds totalTracksCount (e.g. 2 * 10 = 20 > 14)
            if newBuffer.count >= 2 || (totalTracksCount > 0 && trackNum * 10 > totalTracksCount) {
                commitTrackNumber(trackNum)
                return
            }
        }

        // Schedule 1.5s auto-commit delay
        commitTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if let num = Int(directEntryBuffer) {
                    commitTrackNumber(num)
                } else {
                    directEntryBuffer = ""
                }
            }
        }
    }

    private func handlePlayOrCommit() {
        if !directEntryBuffer.isEmpty, let trackNum = Int(directEntryBuffer) {
            commitTrackNumber(trackNum)
        } else {
            onPlay()
        }
    }

    private func commitTrackNumber(_ trackNum: Int) {
        commitTask?.cancel()
        commitTask = nil
        directEntryBuffer = ""

        guard trackNum >= 1 && trackNum <= totalTracksCount else { return }
        onSelectTrack(trackNum - 1)
    }
}

private struct ControlKeypadView: View, Equatable {
    let totalTracksCount: Int
    let playbackState: PlaybackState
    let engineMode: OpticalEngineMode
    let isEjecting: Bool
    let entryIsEmpty: Bool
    let handleDigitPress: (Int) -> Void
    let handlePlayOrCommit: () -> Void
    let onPrevious: () -> Void
    let onPause: () -> Void
    let onStop: () -> Void
    let onNext: () -> Void
    let onLoad: () -> Void
    let onEject: () -> Void
    let onCycleMode: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.totalTracksCount == rhs.totalTracksCount && lhs.playbackState == rhs.playbackState &&
        lhs.engineMode == rhs.engineMode && lhs.isEjecting == rhs.isEjecting && lhs.entryIsEmpty == rhs.entryIsEmpty
    }

    var body: some View {
        VStack(spacing: 8) {
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                GridRow {
                    numericButton(1)
                    numericButton(2)
                    numericButton(3)
                    controlButton("SCAN", disabled: isEjecting, seed: 10, action: onLoad)
                }
                GridRow {
                    numericButton(4)
                    numericButton(5)
                    numericButton(6)
                    controlButton(isEjecting ? "BUSY" : "EJECT", disabled: isEjecting, seed: 11, action: onEject)
                }
                GridRow {
                    numericButton(7)
                    numericButton(8)
                    numericButton(9)
                    controlButton("MODE: \(modeShortTitle)", seed: 12, action: onCycleMode)
                        .tutorialTarget(.cdModeButton)
                }
                GridRow {
                    controlButton("<<", disabled: totalTracksCount == 0, seed: 13, action: onPrevious)
                    numericButton(0)
                    controlButton(">>", disabled: totalTracksCount == 0, seed: 14, action: onNext)
                    controlButton("PAUSE", disabled: playbackState != .playing, seed: 15, action: onPause)
                }
            }
            HStack(spacing: 6) {
                Button(action: handlePlayOrCommit) { Text("PLAY") }
                    .buttonStyle(BeoHardwareButtonStyle(isAccented: playbackState == .playing,
                                                       accentColor: HiFiColors.ledGreen,
                                                       snowSeed: 20))
                    .disabled(totalTracksCount == 0 && entryIsEmpty)
                Button(action: onStop) { Text("STOP") }
                    .buttonStyle(BeoHardwareButtonStyle(isAccented: playbackState == .stopped,
                                                       accentColor: HiFiColors.ledRed,
                                                       snowSeed: 21))
                    .disabled(playbackState == .stopped)
            }
        }
    }

    @ViewBuilder
    private func numericButton(_ digit: Int) -> some View {
        Button {
            handleDigitPress(digit)
        } label: {
            Text("\(digit)")
        }
        .buttonStyle(BeoHardwareButtonStyle(snowSeed: digit))
        .disabled(totalTracksCount == 0)
    }

    private func controlButton(_ title: String, disabled: Bool = false, seed: Int = 0,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).lineLimit(1).minimumScaleFactor(0.7) }
            .buttonStyle(BeoHardwareButtonStyle(snowSeed: seed))
            .disabled(disabled)
    }

    private var modeShortTitle: String {
        switch engineMode {
        case .standard: return "STD"
        case .hiFi: return "HI-FI"
        case .ultraHiFi: return "ULTRA"
        }
    }

}

/// Classic Philips/Sony "COMPACT disc DIGITAL AUDIO" vector emblem.
private struct CompactDiscDigitalAudioLogo: View {
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            ZStack(alignment: .topLeading) {
                // "COMPACT" positioned above "isc"
                Text("COMPACT")
                    .font(.system(size: max(3.5, h * 0.205), weight: .black, design: .default))
                    .tracking(w * 0.016)
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(width: w * 0.68, height: h * 0.20, alignment: .leading)
                    .offset(x: w * 0.315, y: 0)

                // Outlined geometric "d i s c" glyph paths
                Canvas { context, size in
                    let cw = size.width
                    let ch = size.height
                    let strokeW = max(0.8, ch * 0.046)
                    let cornerR = max(0.8, cw * 0.032)

                    func pt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
                        CGPoint(x: nx * cw, y: ny * ch)
                    }

                    func roundedPolygon(_ pts: [CGPoint], radius: CGFloat) -> Path {
                        var path = Path()
                        guard pts.count >= 3 else { return path }
                        let count = pts.count
                        let last = pts[count - 1]
                        let first = pts[0]
                        path.move(to: CGPoint(x: (last.x + first.x) * 0.5, y: (last.y + first.y) * 0.5))
                        for i in 0..<count {
                            let prev = pts[(i - 1 + count) % count]
                            let curr = pts[i]
                            let next = pts[(i + 1) % count]
                            let len1 = hypot(curr.x - prev.x, curr.y - prev.y)
                            let len2 = hypot(next.x - curr.x, next.y - curr.y)
                            let r = min(radius, min(len1, len2) * 0.44)
                            path.addArc(tangent1End: curr, tangent2End: next, radius: r)
                        }
                        path.closeSubpath()
                        return path
                    }

                    var glyphs = Path()

                    // 'd' outer + inner loop
                    glyphs.addPath(roundedPolygon([
                        pt(0.175, 0.02), pt(0.275, 0.02), pt(0.275, 0.745),
                        pt(0.015, 0.745), pt(0.015, 0.245), pt(0.175, 0.245)
                    ], radius: cornerR))
                    glyphs.addRoundedRect(
                        in: CGRect(x: 0.095 * cw, y: 0.355 * ch, width: 0.095 * cw, height: 0.28 * ch),
                        cornerSize: CGSize(width: cornerR * 0.7, height: cornerR * 0.7)
                    )

                    // 'i' dotless bar
                    glyphs.addRoundedRect(
                        in: CGRect(x: 0.32 * cw, y: 0.245 * ch, width: 0.105 * cw, height: 0.50 * ch),
                        cornerSize: CGSize(width: cornerR * 0.85, height: cornerR * 0.85)
                    )

                    // 's' rounded block path
                    glyphs.addPath(roundedPolygon([
                        pt(0.47, 0.245), pt(0.715, 0.245), pt(0.715, 0.365),
                        pt(0.565, 0.365), pt(0.565, 0.445), pt(0.715, 0.445),
                        pt(0.715, 0.745), pt(0.47, 0.745), pt(0.47, 0.625),
                        pt(0.62, 0.625), pt(0.62, 0.545), pt(0.47, 0.545)
                    ], radius: cornerR))

                    // 'c' rounded block path
                    glyphs.addPath(roundedPolygon([
                        pt(0.76, 0.245), pt(0.985, 0.245), pt(0.985, 0.365),
                        pt(0.865, 0.365), pt(0.865, 0.625), pt(0.985, 0.625),
                        pt(0.985, 0.745), pt(0.76, 0.745)
                    ], radius: cornerR))

                    context.stroke(
                        glyphs,
                        with: .color(tint),
                        style: StrokeStyle(lineWidth: strokeW, lineCap: .round, lineJoin: .round)
                    )
                }

                // "DIGITAL AUDIO" spanning full width along the bottom
                Text("DIGITAL  AUDIO")
                    .font(.system(size: max(3.2, h * 0.18), weight: .black, design: .default))
                    .tracking(w * 0.011)
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(width: w, height: h * 0.20, alignment: .center)
                    .offset(y: h * 0.80)
            }
        }
        .accessibilityLabel("Compact Disc Digital Audio")
    }
}
