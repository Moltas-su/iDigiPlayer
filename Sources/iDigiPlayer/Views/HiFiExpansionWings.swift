import SwiftUI

struct HiFiLeftWingView: View, Equatable {
    let currentTime: TimeInterval
    let duration: TimeInterval
    let track: AudioCDTrack?
    let peaks: [Float]
    let isDiscDetected: Bool
    var isChristmasTheme: Bool = false
    let onSeek: (TimeInterval) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.currentTime == rhs.currentTime &&
        lhs.duration == rhs.duration &&
        lhs.track == rhs.track &&
        lhs.peaks == rhs.peaks &&
        lhs.isDiscDetected == rhs.isDiscDetected &&
        lhs.isChristmasTheme == rhs.isChristmasTheme
    }

    var body: some View {
        VStack(spacing: 0) {
            VerticalWaveformScrubberView(
                currentTime: currentTime,
                duration: duration,
                track: track,
                peaks: peaks,
                isDiscDetected: isDiscDetected,
                isChristmasTheme: isChristmasTheme,
                onSeek: onSeek
            )
            .equatable()
        }
        .padding(14)
        .frame(width: DeckMetrics.wingWidth, height: DeckMetrics.wingHeight)
        .modifier(WingSurface(isChristmasTheme: isChristmasTheme))
        .christmasSnowCap(isChristmasTheme, height: 10, cornerRadius: 7, seed: 31, horizontalInset: 2, topOffset: -2.5)
    }
}

/// Full-height sunken sage/olive backlit LCD vertical waveform track overview and interactive timeline scrubber.
/// Designed to authentically match RetroLCDDisplayView and classic iTunes 5 aesthetic.
struct VerticalWaveformScrubberView: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.currentTime == rhs.currentTime && lhs.duration == rhs.duration &&
        lhs.track == rhs.track && lhs.peaks == rhs.peaks &&
        lhs.isDiscDetected == rhs.isDiscDetected &&
        lhs.isChristmasTheme == rhs.isChristmasTheme
    }

    let currentTime: TimeInterval
    let duration: TimeInterval
    let track: AudioCDTrack?
    let peaks: [Float]
    let isDiscDetected: Bool
    var isChristmasTheme: Bool = false
    let onSeek: (TimeInterval) -> Void

    @State private var isScrubbing: Bool = false
    @State private var scrubPreviewTime: TimeInterval = 0.0

    private var activeTime: TimeInterval {
        isScrubbing ? scrubPreviewTime : currentTime
    }

    private var effectiveDuration: TimeInterval {
        duration > 0 ? duration : (track?.duration ?? 0)
    }

    private var trackBadgeText: String {
        if let track = track {
            return String(format: "TRK %02d", track.trackNumber)
        }
        return "TRK --"
    }

    private var formattedElapsedTime: String {
        let t = max(0, Int(activeTime.rounded()))
        return String(format: "%02d:%02d", t / 60, t % 60)
    }

    private var formattedDurationText: String {
        guard effectiveDuration > 0 else { return "--:--" }
        let t = max(0, Int(effectiveDuration.rounded()))
        return String(format: "%02d:%02d", t / 60, t % 60)
    }

    private var formattedRemainingTime: String {
        guard effectiveDuration > 0 else { return "--:--" }
        let remaining = max(0.0, effectiveDuration - activeTime)
        let totalSecs = Int(remaining.rounded())
        return String(format: "-%02d:%02d", totalSecs / 60, totalSecs % 60)
    }

    var body: some View {
        ZStack {
            // Sage-Green Backlit LCD Glass, seated directly in the silver wing.
            ZStack(alignment: .top) {
                // LCD Glass Gradient Background (#E5ECD7 to #CED7BD)
                RoundedRectangle(cornerRadius: 4.5)
                    .fill(
                        LinearGradient(
                            colors: [
                                isChristmasTheme ? HiFiColors.christmasLcdGlassTop : HiFiColors.lcdGlassTop,
                                isChristmasTheme ? HiFiColors.christmasLcdGlassBottom : HiFiColors.lcdGlassBottom
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                // Subtle diagonal specular glare across the top of the glass
                VStack {
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.24),
                            Color.white.opacity(0.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 4.5))
                    Spacer()
                }

                // 3. LCD Screen Content Elements
                VStack(spacing: 0) {
                    // Top Header: TRK Badge & Mode/Timeline indicator
                    HStack(alignment: .center) {
                        FadeLCDText(
                            text: trackBadgeText,
                            font: .system(size: 11, weight: .bold, design: .monospaced),
                            color: HiFiColors.lcdText,
                            alignment: .leading,
                            fadeInDuration: 0.45,
                            fadeOutDuration: 0.18
                        )

                        Spacer()

                        Text("TIMELINE")
                            .font(.system(size: 9, weight: .heavy, design: .monospaced))
                            .foregroundStyle(HiFiColors.lcdText)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .overlay(
                                RoundedRectangle(cornerRadius: 2.5)
                                    .stroke(HiFiColors.lcdText, lineWidth: 1)
                            )
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                    .padding(.bottom, 4)

                    // Etched Divider Line
                    Rectangle()
                        .fill(HiFiColors.lcdText.opacity(0.35))
                        .frame(height: 1)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)

                    // Elapsed Time Subheader
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("ELAPSED")
                                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdText)
                            Text(formattedElapsedTime)
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdText)
                        }
                        Spacer()
                        if isScrubbing {
                            Text("SEEK")
                                .font(.system(size: 8, weight: .heavy, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdGlassTop)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(HiFiColors.lcdText, in: RoundedRectangle(cornerRadius: 2))
                        } else {
                            Text("▼ −6dB")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdText)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)

                    // Vertical Waveform Lane & Scrubber
                    GeometryReader { laneGeo in
                        let laneWidth = laneGeo.size.width
                        let laneHeight = laneGeo.size.height
                        let progressFraction = effectiveDuration > 0
                            ? max(0.0, min(1.0, activeTime / effectiveDuration))
                            : 0.0
                        let thumbY = VerticalScrubberGeometry.yPosition(
                            forTime: activeTime,
                            duration: effectiveDuration,
                            trackHeight: laneHeight
                        )

                        let thumbCenterY = max(7, min(laneHeight - 7, thumbY))

                        ZStack(alignment: .topLeading) {
                            WaveformLaneStaticBackground(laneWidth: laneWidth, laneHeight: laneHeight)
                                .equatable()
                            Rectangle()
                                .fill(HiFiColors.lcdTrackFill)
                                .frame(width: 4, height: effectiveDuration > 0 ? thumbCenterY : 0)
                                .frame(width: 4, height: laneHeight, alignment: .top)
                                .clipShape(RoundedRectangle(cornerRadius: 1.5))
                                .position(x: laneWidth / 2, y: laneHeight / 2)
                                .allowsHitTesting(false)

                            // Symmetrical Amplitude Peak Bars (only once an envelope exists)
                            if !peaks.isEmpty {
                                let playedBarCount = Int((progressFraction * Double(peaks.count)).rounded(.down))
                                WaveformPeakBarsCanvas(peaks: peaks, playedBarCount: playedBarCount)
                                    .equatable()
                                    .allowsHitTesting(false)
                            }

                            // Playhead hairline (only meaningful with a loaded track)
                            if effectiveDuration > 0 {
                                Rectangle()
                                    .fill(HiFiColors.lcdText.opacity(0.75))
                                    .frame(width: laneWidth - 16, height: 1)
                                    .position(x: laneWidth / 2, y: thumbCenterY)
                                    .allowsHitTesting(false)
                            }

                            // Classic metallic iTunes 5 diamond thumb, always visible
                            DiamondShape()
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color(white: 0.98),
                                            Color(white: 0.82),
                                            Color(white: 0.70)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .frame(width: 13, height: 13)
                                .overlay(
                                    DiamondShape()
                                        .stroke(Color(red: 0.2, green: 0.25, blue: 0.18), lineWidth: 1)
                                )
                                .shadow(color: Color.black.opacity(0.35), radius: 1.5, x: 0, y: 1)
                                .position(x: laneWidth / 2, y: thumbCenterY)
                                .allowsHitTesting(false)
                        }
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                                .onChanged { value in
                                    isScrubbing = true
                                    scrubPreviewTime = VerticalScrubberGeometry.time(
                                        forY: value.location.y,
                                        trackHeight: laneHeight,
                                        duration: effectiveDuration
                                    )
                                }
                                .onEnded { value in
                                    let target = VerticalScrubberGeometry.time(
                                        forY: value.location.y,
                                        trackHeight: laneHeight,
                                        duration: effectiveDuration
                                    )
                                    scrubPreviewTime = target
                                    onSeek(target)
                                    isScrubbing = false
                                }
                        )
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 3))

                    // Bottom Divider Line
                    Rectangle()
                        .fill(HiFiColors.lcdText.opacity(0.35))
                        .frame(height: 1)
                        .padding(.horizontal, 6)
                        .padding(.top, 6)
                        .padding(.bottom, 4)

                    // Footer Timestamps: Total Duration & Remaining Time
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("TOTAL")
                                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdText)
                            FadeLCDText(
                                text: formattedDurationText,
                                font: .system(size: 11, weight: .bold, design: .monospaced),
                                color: HiFiColors.lcdText,
                                alignment: .leading,
                                fadeInDuration: 0.45,
                                fadeOutDuration: 0.18
                            )
                        }

                        Spacer()

                        VStack(alignment: .trailing, spacing: 1) {
                            Text("REMAINING")
                                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdText)
                            Text(formattedRemainingTime)
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdText)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                }
                .padding(6)
            }
            .lcdBacklightDimmed(!isDiscDetected, shape: RoundedRectangle(cornerRadius: 4.5))
            .iTunesRecessedBevel(RoundedRectangle(cornerRadius: 4.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Vertical waveform track scrubber")
        .accessibilityValue("\(formattedElapsedTime) of \(formattedDurationText), \(formattedRemainingTime) remaining")
        .accessibilityAdjustableAction { direction in
            let step: TimeInterval = 5.0
            let newTime = direction == .increment
                ? min(effectiveDuration, currentTime + step)
                : max(0.0, currentTime - step)
            onSeek(newTime)
        }
    }
}

/// Equatable waveform peak bars canvas with -6 dB visual headroom scaling and dynamic contrast shaping
/// so mastered CDs look clean and articulate rather than a brick-wall block.
private struct WaveformPeakBarsCanvas: View, Equatable {
    let peaks: [Float]
    let playedBarCount: Int

    nonisolated static func == (lhs: WaveformPeakBarsCanvas, rhs: WaveformPeakBarsCanvas) -> Bool {
        lhs.playedBarCount == rhs.playedBarCount && lhs.peaks == rhs.peaks
    }

    var body: some View {
        Canvas { context, size in
            let count = peaks.count
            guard count > 0 else { return }
            let stepY = size.height / CGFloat(count)
            let centerX = size.width / 2
            let maxHalfWidth = max(8.0, (size.width - 42) / 2) * 0.52
            let barHeight = max(0.85, stepY - 1.05)

            var playedPath = Path()
            var unplayedPath = Path()

            for i in 0..<count {
                let rawPeak = max(0.0, min(1.0, Double(peaks[i])))
                let shapedPeak = CGFloat(pow(rawPeak, 1.65))
                let normalizedPeak = max(0.05, min(1.0, shapedPeak))
                let barHalfW = normalizedPeak * maxHalfWidth
                let barY = CGFloat(i) * stepY + stepY * 0.5

                let rect = CGRect(
                    x: centerX - barHalfW,
                    y: barY - barHeight / 2,
                    width: barHalfW * 2,
                    height: barHeight
                )

                if i <= playedBarCount {
                    playedPath.addRoundedRect(in: rect, cornerSize: CGSize(width: 0.5, height: 0.5))
                } else {
                    unplayedPath.addRoundedRect(in: rect, cornerSize: CGSize(width: 0.5, height: 0.5))
                }
            }

            context.fill(unplayedPath, with: .color(HiFiColors.lcdTrackGroove))
            context.fill(playedPath, with: .color(HiFiColors.lcdTrackFill))
        }
    }
}

// MARK: - Dual Large Split-Screen Direct-Touch LCD Controller Wing

enum RemoteScreenWidgetMode: Int, CaseIterable, Identifiable, Equatable {
    case oscilloscope = 0
    case volumeGain = 1

    var id: Int { rawValue }

    var shortTitle: String {
        switch self {
        case .oscilloscope: return "OSCILLOSCOPE"
        case .volumeGain:   return "VOL / GAIN"
        }
    }

    var tabLabel: String {
        switch self {
        case .oscilloscope: return "SCOPE"
        case .volumeGain:   return "VOL"
        }
    }

    func next() -> RemoteScreenWidgetMode {
        let all = Self.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx + 1) % all.count]
    }

    func previous() -> RemoteScreenWidgetMode {
        let all = Self.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx - 1 + all.count) % all.count]
    }
}

struct HiFiRightWingView: View, Equatable {
    let isDiscDetected: Bool
    let isPlaying: Bool
    let playback: AudioPlaybackController
    let outputDeviceName: String
    let sampleSliceProvider: (Double, Int) -> [Float]
    let onAppearRefreshOutput: () -> Void
    let isChristmasTheme: Bool

    init(
        isDiscDetected: Bool = true,
        isPlaying: Bool,
        playback: AudioPlaybackController,
        outputDeviceName: String,
        sampleSliceProvider: @escaping (Double, Int) -> [Float],
        onAppearRefreshOutput: @escaping () -> Void,
        isChristmasTheme: Bool = false
    ) {
        self.isDiscDetected = isDiscDetected
        self.isPlaying = isPlaying
        self.playback = playback
        self.outputDeviceName = outputDeviceName
        self.sampleSliceProvider = sampleSliceProvider
        self.onAppearRefreshOutput = onAppearRefreshOutput
        self.isChristmasTheme = isChristmasTheme
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isDiscDetected == rhs.isDiscDetected &&
        lhs.isPlaying == rhs.isPlaying &&
        lhs.playback === rhs.playback &&
        lhs.outputDeviceName == rhs.outputDeviceName &&
        lhs.isChristmasTheme == rhs.isChristmasTheme
    }

    @AppStorage("iDigiPlayer.rightWing.topScreenMode")
    private var topScreenModeRaw: Int = RemoteScreenWidgetMode.oscilloscope.rawValue
    @AppStorage("iDigiPlayer.rightWing.bottomScreenMode")
    private var bottomScreenModeRaw: Int = RemoteScreenWidgetMode.volumeGain.rawValue
    @AppStorage("iDigiPlayer.rightWing.scopeGainDB")
    private var scopeGainDBStorage: Double = 0.0
    @AppStorage("iDigiPlayer.rightWing.scopeWindowSeconds")
    private var scopeWindowSecondsStorage: Double = 0.04 // 40 ms default sliding window

    private var topScreenModeBinding: Binding<RemoteScreenWidgetMode> {
        Binding(
            get: { RemoteScreenWidgetMode(rawValue: topScreenModeRaw) ?? .oscilloscope },
            set: { topScreenModeRaw = $0.rawValue }
        )
    }

    private var bottomScreenModeBinding: Binding<RemoteScreenWidgetMode> {
        Binding(
            get: { RemoteScreenWidgetMode(rawValue: bottomScreenModeRaw) ?? .volumeGain },
            set: { bottomScreenModeRaw = $0.rawValue }
        )
    }

    private var scopeGainDBBinding: Binding<Float> {
        Binding(
            get: {
                let v = Float(scopeGainDBStorage)
                return v.isFinite ? max(-12.0, min(24.0, v)) : 0.0
            },
            set: { scopeGainDBStorage = Double(max(-12.0, min(24.0, $0))) }
        )
    }

    private var scopeWindowSecondsBinding: Binding<Double> {
        Binding(
            get: {
                scopeWindowSecondsStorage.isFinite ? max(0.005, min(0.250, scopeWindowSecondsStorage)) : 0.04
            },
            set: { scopeWindowSecondsStorage = max(0.005, min(0.250, $0)) }
        )
    }

    var body: some View {
        VStack(spacing: 12) {
            // 1. TOP LARGE INTERACTIVE LCD SCREEN (DISP 1)
            InteractiveSplitLCDView(
                slotLabel: "DISP 1",
                isDiscDetected: isDiscDetected,
                mode: topScreenModeBinding,
                isPlaying: isPlaying,
                scopeGainDB: scopeGainDBBinding,
                scopeWindowSeconds: scopeWindowSecondsBinding,
                sampleSliceProvider: sampleSliceProvider,
                playback: playback,
                outputDeviceName: outputDeviceName,
                isChristmasTheme: isChristmasTheme
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 2. MACHINED CENTER SPLIT GROOVE
            Rectangle()
                .fill(Color.black.opacity(0.26))
                .frame(height: 1.5)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(Color.white.opacity(0.55))
                        .frame(height: 1)
                        .offset(y: 1)
                }
                .padding(.horizontal, 2)

            // 3. BOTTOM LARGE INTERACTIVE LCD SCREEN (DISP 2)
            InteractiveSplitLCDView(
                slotLabel: "DISP 2",
                isDiscDetected: isDiscDetected,
                mode: bottomScreenModeBinding,
                isPlaying: isPlaying,
                scopeGainDB: scopeGainDBBinding,
                scopeWindowSeconds: scopeWindowSecondsBinding,
                sampleSliceProvider: sampleSliceProvider,
                playback: playback,
                outputDeviceName: outputDeviceName,
                isChristmasTheme: isChristmasTheme
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(14)
        .frame(width: DeckMetrics.wingWidth, height: DeckMetrics.wingHeight)
        .modifier(WingSurface(isChristmasTheme: isChristmasTheme))
        .christmasSnowCap(isChristmasTheme, height: 10, cornerRadius: 7, seed: 32, horizontalInset: 2, topOffset: -2.5)
        .onAppear(perform: onAppearRefreshOutput)
    }
}

// MARK: - Large Interactive Sunken Sage LCD Screen

private struct InteractiveSplitLCDView: View {
    let slotLabel: String
    let isDiscDetected: Bool
    @Binding var mode: RemoteScreenWidgetMode
    let isPlaying: Bool
    @Binding var scopeGainDB: Float
    @Binding var scopeWindowSeconds: Double
    let sampleSliceProvider: (Double, Int) -> [Float]
    let playback: AudioPlaybackController
    let outputDeviceName: String
    var isChristmasTheme: Bool = false

    // Drag gesture anchor states for smooth vertical mouse dragging
    @State private var gainDragAnchor: Float? = nil
    @State private var winDragAnchor: Double? = nil

    var body: some View {
        ZStack {
            // Sage-Green Backlit LCD Glass seated directly in the brushed silver wing
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 4.5)
                    .fill(
                        LinearGradient(
                            colors: [
                                isChristmasTheme ? HiFiColors.christmasLcdGlassTop : HiFiColors.lcdGlassTop,
                                isChristmasTheme ? HiFiColors.christmasLcdGlassBottom : HiFiColors.lcdGlassBottom
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                LinearGradient(
                    colors: [Color.white.opacity(0.24), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 4.5))

                VStack(spacing: 6) {
                    // 1. Interactive Header Bar: Slot Label + Clickable Mode Switcher
                    HStack(spacing: 4) {
                        Text(slotLabel)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(HiFiColors.lcdTextDim)

                        Spacer()

                        Button {
                            mode = mode.previous()
                        } label: {
                            Text("◀")
                                .font(.system(size: 8.5, weight: .black, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdText)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            mode = mode.next()
                        } label: {
                            Text(mode.shortTitle)
                                .font(.system(size: 9, weight: .heavy, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 2.5)
                                        .stroke(HiFiColors.lcdText, lineWidth: 1)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            mode = mode.next()
                        } label: {
                            Text("▶")
                                .font(.system(size: 8.5, weight: .black, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdText)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 2)

                    // Mode Tab Bar (Direct 1-Click Mode Selection on the LCD)
                    HStack(spacing: 3) {
                        ForEach(RemoteScreenWidgetMode.allCases) { tab in
                            let isSelected = (tab == mode)
                            Button {
                                mode = tab
                            } label: {
                                Text(tab.tabLabel)
                                    .font(.system(size: 7.5, weight: isSelected ? .heavy : .semibold, design: .monospaced))
                                    .foregroundStyle(isSelected ? HiFiColors.lcdGlassTop : HiFiColors.lcdTextDim)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: 2)
                                            .fill(isSelected ? HiFiColors.lcdText : HiFiColors.lcdTrackGroove.opacity(0.35))
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Rectangle()
                        .fill(HiFiColors.lcdText.opacity(0.35))
                        .frame(height: 1)

                    // 2. Main Interactive Screen Body
                    Group {
                        switch mode {
                        case .oscilloscope:
                            verticalOscilloscopeContent
                        case .volumeGain:
                            VolumeGainControlView(
                                playback: playback,
                                outputDeviceName: outputDeviceName
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .lcdBacklightDimmed(!isDiscDetected, shape: RoundedRectangle(cornerRadius: 4.5))
            .iTunesRecessedBevel(RoundedRectangle(cornerRadius: 4.5))
        }
    }

    // MARK: - Mode 1: 90° Rotated Vertical Oscilloscope + Drag-Up/Down GAIN & WIN Controls

    private var verticalOscilloscopeContent: some View {
        let windowMS = Int((scopeWindowSeconds * 1000.0).rounded())
        return VStack(spacing: 6) {
            // Vertical Oscilloscope Lane (Time runs Top -> Bottom, Amplitude deflects Left <-> Right)
            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isPlaying)) { context in
                let _ = context.date
                let slice = sampleSliceProvider(scopeWindowSeconds, 240)
                VerticalOscilloscopeWaveCanvas(
                    samples: slice,
                    gainDB: scopeGainDB
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            // Dragging vertically anywhere on the scope screen also adjusts gain smoothly
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .local)
                    .onChanged { value in
                        if gainDragAnchor == nil {
                            gainDragAnchor = scopeGainDB
                        }
                        let base = gainDragAnchor ?? scopeGainDB
                        // Dragging up (negative translation.height) increases gain
                        let deltaDB = Float(-value.translation.height / 10.0)
                        scopeGainDB = max(-6.0, min(12.0, ((base + deltaDB) * 2.0).rounded() / 2.0))
                    }
                    .onEnded { _ in
                        gainDragAnchor = nil
                    }
            )

            // Bottom Interactive Control Pills (Drag Up/Down on GAIN or WIN)
            HStack(spacing: 6) {
                // Interactive WIN / Zoom Pill (Click to cycle, or Drag Up/Down to sweep 10ms...100ms)
                HStack(spacing: 2) {
                    Text("⇅")
                        .font(.system(size: 7.5, weight: .black, design: .monospaced))
                    Text("\(windowMS)ms WIN")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                }
                .foregroundStyle(HiFiColors.lcdText)
                .padding(.horizontal, 6)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(HiFiColors.lcdTrackGroove.opacity(0.45))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 2.5)
                        .stroke(HiFiColors.lcdText.opacity(0.7), lineWidth: 0.8)
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    if scopeWindowSeconds < 0.03 {
                        scopeWindowSeconds = 0.04
                    } else if scopeWindowSeconds < 0.06 {
                        scopeWindowSeconds = 0.08
                    } else {
                        scopeWindowSeconds = 0.02
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .local)
                        .onChanged { value in
                            if winDragAnchor == nil {
                                winDragAnchor = scopeWindowSeconds
                            }
                            let base = winDragAnchor ?? scopeWindowSeconds
                            let deltaSec = Double(-value.translation.height) * 0.0008
                            scopeWindowSeconds = max(0.01, min(0.10, base + deltaSec))
                        }
                        .onEnded { _ in
                            winDragAnchor = nil
                        }
                )
                .help("Click to cycle zoom, or drag up/down to adjust window ms")

                Spacer(minLength: 0)

                // Interactive Draggable GAIN Button (Drag Up/Down to change Gain, Double-Click to reset to 0dB)
                HStack(spacing: 3) {
                    Text("⇅")
                        .font(.system(size: 8, weight: .black, design: .monospaced))
                    Text(String(format: "GAIN %+.1fdB", scopeGainDB))
                        .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                }
                .foregroundStyle(HiFiColors.lcdGlassTop)
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(HiFiColors.lcdText)
                )
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    scopeGainDB = 0.0
                }
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .local)
                        .onChanged { value in
                            if gainDragAnchor == nil {
                                gainDragAnchor = scopeGainDB
                            }
                            let base = gainDragAnchor ?? scopeGainDB
                            let deltaDB = Float(-value.translation.height / 8.0)
                            scopeGainDB = max(-6.0, min(12.0, ((base + deltaDB) * 2.0).rounded() / 2.0))
                        }
                        .onEnded { _ in
                            gainDragAnchor = nil
                        }
                )
                .help("Drag up or down to adjust oscilloscope gain (double-click to reset)")
            }
        }
    }
}

/// Isolated volume & gain LCD content that subscribes to `masterLevelsPublisher`
/// so dragging volume never invalidates parent deck or library views.
private struct VolumeGainControlView: View {
    let playback: AudioPlaybackController
    let outputDeviceName: String

    @State private var levels: AudioPlaybackController.MasterAudioLevels
    @State private var boostDragAnchor: (vol: Float, boost: Float)? = nil

    init(playback: AudioPlaybackController, outputDeviceName: String) {
        self.playback = playback
        self.outputDeviceName = outputDeviceName
        self._levels = State(initialValue: playback.masterLevelsPublisher.value)
    }

    var body: some View {
        let volume = levels.volume
        let softwareBoostDB = levels.softwareBoostDB
        let isMuted = levels.isMuted

        let statusTag: String = {
            if isMuted || volume <= 0.0001 { return "MUTED" }
            if softwareBoostDB > 0.01 { return String(format: "BOOST +%0.1fdB", softwareBoostDB) }
            if volume < 0.995 { return "LOWERED" }
            return "UNITY 0dB"
        }()

        let dbString: String = {
            if isMuted { return "MUTE" }
            if volume <= 0.0001 { return "−∞ dB" }
            let totalDB = (20.0 * log10(Double(volume))) + Double(softwareBoostDB)
            return String(format: "%+.1f dB", totalDB)
        }()

        let pct = isMuted ? 0 : Int((Double(volume) * pow(10.0, Double(softwareBoostDB) / 20.0) * 100.0).rounded())

        return VStack(spacing: 8) {
            // Top Readout Row
            HStack(alignment: .firstTextBaseline) {
                Text(dbString)
                    .font(.system(size: 19, weight: .black, design: .monospaced))
                    .foregroundStyle(HiFiColors.lcdText)
                Spacer()
                Text("\(pct)%")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(HiFiColors.lcdText)
            }
            .padding(.top, 2)

            // Interactive Segmented Level Slider (Supports dragging Up/Down OR Left/Right!)
            GeometryReader { geo in
                let totalSegments = 16
                let unitySegments = 12
                let activeSegments: Int = {
                    if isMuted || volume <= 0.0001 { return 0 }
                    if softwareBoostDB > 0 {
                        let boostSegs = Int(((softwareBoostDB / 6.0) * 4.0).rounded())
                        return min(totalSegments, unitySegments + boostSegs)
                    }
                    return Int((volume * Float(unitySegments)).rounded())
                }()

                VStack(spacing: 4) {
                    HStack(spacing: 2.5) {
                        ForEach(0..<totalSegments, id: \.self) { seg in
                            let isBoostZone = seg >= unitySegments
                            let isFilled = seg < activeSegments
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(isFilled ? HiFiColors.lcdText : HiFiColors.lcdTrackGroove.opacity(0.55))
                                .overlay {
                                    if isBoostZone && !isFilled {
                                        RoundedRectangle(cornerRadius: 1.5)
                                            .stroke(HiFiColors.lcdText.opacity(0.5), lineWidth: 0.8)
                                    }
                                }
                        }
                    }
                    .frame(maxHeight: .infinity)

                    // Scale Markers under the Segmented Bar
                    HStack {
                        Text("−∞")
                        Spacer()
                        Text("−6dB")
                        Spacer()
                        Text("0dB")
                            .fontWeight(.black)
                        Spacer()
                        Text("+6dB")
                    }
                    .font(.system(size: 7.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HiFiColors.lcdTextDim)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            let useVertical = abs(value.translation.height) > abs(value.translation.width) && hypot(value.translation.width, value.translation.height) > 4
                            if useVertical {
                                if boostDragAnchor == nil {
                                    boostDragAnchor = (volume, softwareBoostDB)
                                }
                                let anchor = boostDragAnchor ?? (volume, softwareBoostDB)
                                let combinedStart = anchor.vol + (anchor.boost / 6.0) * 0.3333
                                let delta = Float(-value.translation.height / 110.0)
                                applyCombinedLevel(combinedStart + delta)
                            } else {
                                let frac = Float(max(0.0, min(1.0, value.location.x / max(1, geo.size.width))))
                                applyCombinedLevel(frac * 1.3333)
                            }
                        }
                        .onEnded { _ in
                            boostDragAnchor = nil
                        }
                )
            }
            .frame(maxHeight: .infinity)

            // Interactive Direct Control Row: [MUTE] | [0dB UNITY] | [⇅ GAIN / BOOST]
            HStack(spacing: 5) {
                Button {
                    playback.toggleMute()
                } label: {
                    Text(isMuted ? "MUTED" : "MUTE")
                        .font(.system(size: 8, weight: .heavy, design: .monospaced))
                        .foregroundStyle(isMuted ? HiFiColors.lcdGlassTop : HiFiColors.lcdText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: 2.5)
                                .fill(isMuted ? HiFiColors.lcdText : HiFiColors.lcdTrackGroove.opacity(0.45))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 2.5)
                                .stroke(HiFiColors.lcdText, lineWidth: 0.8)
                        )
                }
                .buttonStyle(.plain)

                Button {
                    playback.setCombinedMasterLevel(volume: 1.0, softwareBoostDB: 0.0, unmuteIfMuted: true)
                } label: {
                    Text("0dB")
                        .font(.system(size: 8, weight: .heavy, design: .monospaced))
                        .foregroundStyle(HiFiColors.lcdText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: 2.5)
                                .fill(HiFiColors.lcdTrackGroove.opacity(0.45))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 2.5)
                                .stroke(HiFiColors.lcdText, lineWidth: 0.8)
                        )
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                // Draggable GAIN / BOOST Pill (Drag Up or Down to adjust Volume / Software Boost)
                HStack(spacing: 2) {
                    Text("⇅")
                        .font(.system(size: 8, weight: .black, design: .monospaced))
                    Text(statusTag)
                        .font(.system(size: 8, weight: .heavy, design: .monospaced))
                        .lineLimit(1)
                }
                .foregroundStyle(HiFiColors.lcdGlassTop)
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(HiFiColors.lcdText)
                )
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .local)
                        .onChanged { value in
                            if boostDragAnchor == nil {
                                boostDragAnchor = (volume, softwareBoostDB)
                            }
                            let anchor = boostDragAnchor ?? (volume, softwareBoostDB)
                            let combinedStart = anchor.vol + (anchor.boost / 6.0) * 0.3333
                            let delta = Float(-value.translation.height / 100.0)
                            applyCombinedLevel(combinedStart + delta)
                        }
                        .onEnded { _ in
                            boostDragAnchor = nil
                        }
                )
                .help("Drag up or down to adjust volume and software gain boost")
            }

            // Active Output Footer
            HStack {
                Text("OUTPUT")
                    .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(HiFiColors.lcdTextDim)
                Spacer()
                Text(outputDeviceName)
                    .font(.system(size: 8, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HiFiColors.lcdText)
                    .lineLimit(1)
            }
        }
        .onReceive(playback.masterLevelsPublisher) { updated in
            levels = updated
        }
    }

    /// Maps a combined scalar in `0.0 ... 1.3333` (`0.0 ... 1.0` = standard volume, `1.0 ... 1.3333` = `0 ... +6 dB` boost).
    private func applyCombinedLevel(_ combined: Float) {
        let clamped = max(0.0, min(1.3333, combined))
        if clamped <= 1.0 {
            playback.setCombinedMasterLevel(volume: clamped, softwareBoostDB: 0.0, unmuteIfMuted: true)
        } else {
            let boostFrac = (clamped - 1.0) / 0.3333
            let quantizedBoost = max(0.0, min(6.0, (boostFrac * 12.0).rounded() / 2.0))
            playback.setCombinedMasterLevel(volume: 1.0, softwareBoostDB: quantizedBoost, unmuteIfMuted: true)
        }
    }
}

/// 90°-Rotated Vertical Oscilloscope Canvas:
/// Time flows top-to-bottom along Y; waveform amplitude deflects left-and-right around `midX`.
private struct VerticalOscilloscopeWaveCanvas: View {
    let samples: [Float]
    let gainDB: Float

    var body: some View {
        Canvas { context, size in
            let midX = size.width / 2
            guard samples.count > 1 else {
                var flatPath = Path()
                flatPath.move(to: CGPoint(x: midX, y: 0))
                flatPath.addLine(to: CGPoint(x: midX, y: size.height))
                context.stroke(flatPath, with: .color(HiFiColors.lcdText), lineWidth: 1.5)
                return
            }

            let gainLinear = CGFloat(pow(10.0, Double(gainDB) / 20.0))
            let stepY = size.height / CGFloat(samples.count - 1)
            let maxAmpX = max(1.0, midX - 8.0)

            var wavePath = Path()
            for (i, sample) in samples.enumerated() {
                let y = CGFloat(i) * stepY
                let scaled = max(-1.0, min(1.0, CGFloat(sample) * gainLinear))
                let x = midX + scaled * maxAmpX
                if i == 0 {
                    wavePath.move(to: CGPoint(x: x, y: y))
                } else {
                    wavePath.addLine(to: CGPoint(x: x, y: y))
                }
            }

            context.stroke(
                wavePath,
                with: .color(HiFiColors.lcdText),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            )
        }
        .background { OscilloscopeGraticule().equatable() }
    }
}

/// Independent of sample/gain updates; only geometry changes invalidate the texture.
private struct OscilloscopeGraticule: View, Equatable {
    var body: some View {
        Canvas { context, size in
            let midX = size.width / 2
            let midY = size.height / 2

            // Subtle vertical & horizontal oscilloscope graticule + edge calibration ticks
            var gridPath = Path()
            gridPath.move(to: CGPoint(x: midX, y: 0))
            gridPath.addLine(to: CGPoint(x: midX, y: size.height))
            gridPath.move(to: CGPoint(x: 0, y: midY))
            gridPath.addLine(to: CGPoint(x: size.width, y: midY))

            let tickSteps = 16
            for i in 0...tickSteps {
                let y = size.height * CGFloat(i) / CGFloat(tickSteps)
                let tickW: CGFloat = (i % 4 == 0) ? 5 : 2.5
                gridPath.move(to: CGPoint(x: 1, y: y))
                gridPath.addLine(to: CGPoint(x: 1 + tickW, y: y))
                gridPath.move(to: CGPoint(x: size.width - 1 - tickW, y: y))
                gridPath.addLine(to: CGPoint(x: size.width - 1, y: y))
            }
            context.stroke(gridPath, with: .color(HiFiColors.lcdTrackGroove.opacity(0.65)), lineWidth: 0.75)

        }
        .background(
            RoundedRectangle(cornerRadius: 3)
                .fill(HiFiColors.lcdTrackGroove.opacity(0.22))
        )
        .drawingGroup()
    }
}

private struct WingSurface: ViewModifier {
    var isChristmasTheme: Bool = false

    func body(content: Content) -> some View {
        content
            .foregroundStyle(Color(red: 0.14, green: 0.15, blue: 0.17))
            .background {
                BrushedAluminumSurface(
                    cornerRadius: 7,
                    isDarkAnodized: false,
                    shadowColor: .black.opacity(0.55),
                    shadowRadius: 10,
                    shadowY: 6,
                    isChristmasTheme: isChristmasTheme
                )
            }
    }
}

private struct WaveformLaneStaticBackground: View, Equatable {
    let laneWidth: CGFloat
    let laneHeight: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Lane background recess
            RoundedRectangle(cornerRadius: 3)
                .fill(HiFiColors.lcdTrackGroove.opacity(0.20))

            // Level / time tick markings along both lane edges:
            // major every 10%, minor every 2.5%.
            Canvas { context, size in
                let minorCount = 40
                var majorPath = Path()
                var minorPath = Path()
                for i in 0...minorCount {
                    let y = min(size.height - 0.5, max(0.5, size.height * CGFloat(i) / CGFloat(minorCount)))
                    let isMajor = i % 4 == 0
                    let length: CGFloat = isMajor ? 6 : 3
                    let leftRect = CGRect(x: 1, y: y - 0.5, width: length, height: 1)
                    let rightRect = CGRect(x: size.width - 1 - length, y: y - 0.5, width: length, height: 1)
                    if isMajor {
                        majorPath.addRect(leftRect)
                        majorPath.addRect(rightRect)
                    } else {
                        minorPath.addRect(leftRect)
                        minorPath.addRect(rightRect)
                    }
                }
                context.fill(majorPath, with: .color(HiFiColors.lcdText.opacity(0.55)))
                context.fill(minorPath, with: .color(HiFiColors.lcdText.opacity(0.28)))
            }
            .allowsHitTesting(false)

            // Crisp recessed iTunes 5 center groove (dark inner edge + light lip)
            RoundedRectangle(cornerRadius: 1.5)
                .fill(HiFiColors.lcdTrackGroove)
                .frame(width: 4, height: laneHeight)
                .overlay(alignment: .leading) {
                    Rectangle().fill(HiFiColors.lcdText.opacity(0.45)).frame(width: 1)
                }
                .overlay(alignment: .trailing) {
                    Rectangle().fill(Color.white.opacity(0.55)).frame(width: 1)
                }
                .clipShape(RoundedRectangle(cornerRadius: 1.5))
                .position(x: laneWidth / 2, y: laneHeight / 2)
                .allowsHitTesting(false)
        }
    }
}
