//
//  RetroLCDDisplayView.swift
//  iDigiPlayer
//
//  Sunken sage/olive backlit LCD display inspired by iTunes 5 and the B&O Beo4 LCD.
//  Features:
//  - Recessed bezel with inner shadow
//  - Top status line: Track badge, Engine mode badge, Drive RPM / RAM cache status,
//    or flashing direct-entry overlay (GOTO TRK 12_)
//  - Center line: Bold track title
//  - Bottom line: Elapsed time, iTunes 5 diamond-thumb scrubber, remaining time
//  - Integrated thin RAM cache progress line on the bottom edge
//  - Permanently integrated 3-row scrollable track browser (click a row to play it)
//  - Scrubbing previews locally while dragging; one seek is committed on release
//

import SwiftUI

public struct RetroLCDDisplayView: View, Equatable {
    nonisolated public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.currentTrackNumber == rhs.currentTrackNumber &&
        lhs.totalTracksCount == rhs.totalTracksCount &&
        lhs.trackTitle == rhs.trackTitle &&
        lhs.engineMode == rhs.engineMode &&
        lhs.isDriveSpunDown == rhs.isDriveSpunDown &&
        lhs.isDiscDetected == rhs.isDiscDetected &&
        abs(lhs.ramCacheProgress - rhs.ramCacheProgress) < 0.002 &&
        lhs.reportedHardwareSpeedKBps == rhs.reportedHardwareSpeedKBps &&
        lhs.reportedHardwareSpeedX == rhs.reportedHardwareSpeedX &&
        lhs.formattedReadSpeed == rhs.formattedReadSpeed &&
        lhs.isBuffering == rhs.isBuffering &&
        lhs.playbackState == rhs.playbackState &&
        lhs.currentTime == rhs.currentTime &&
        lhs.duration == rhs.duration &&
        lhs.formattedCurrentTime == rhs.formattedCurrentTime &&
        lhs.directEntryBuffer == rhs.directEntryBuffer &&
        lhs.tracks == rhs.tracks &&
        lhs.cachedTrackIDs == rhs.cachedTrackIDs &&
        lhs.isChristmasTheme == rhs.isChristmasTheme
    }
    public let currentTrackNumber: Int
    public let totalTracksCount: Int
    public let trackTitle: String
    public let engineMode: OpticalEngineMode
    public let isDriveSpunDown: Bool
    public let isDiscDetected: Bool
    public let ramCacheProgress: Double
    public let reportedHardwareSpeedKBps: UInt16
    public let reportedHardwareSpeedX: Double
    public let formattedReadSpeed: String
    public let isBuffering: Bool
    public let playbackState: PlaybackState
    public let currentTime: TimeInterval
    public let duration: TimeInterval
    public let formattedCurrentTime: String
    public let directEntryBuffer: String
    public let tracks: [AudioCDTrack]
    public let cachedTrackIDs: Set<Int>
    public let isChristmasTheme: Bool
    public let onSeek: (TimeInterval) -> Void
    public let onSelectTrack: (Int) -> Void

    /// Height of the closed LCD module (legacy reference).
    nonisolated public static let closedHeight: CGFloat = 110
    /// One embedded track row; the browser shows exactly three at a time.
    nonisolated public static let listRowHeight: CGFloat = 22
    nonisolated public static let listVisibleRows: Int = 3
    /// Extra glass height for the embedded 3-row browser (3 × 22pt rows + divider/padding).
    nonisolated public static let listExtraHeight: CGFloat = listRowHeight * CGFloat(listVisibleRows) + 10

    /// Canonical permanent height of the Retro LCD module with the integrated 3-row track browser.
    nonisolated public static let canonicalHeight: CGFloat = closedHeight + listExtraHeight // 186pt
    /// Brushed-silver housing margin around the glass on every side (owned by ContentView).
    nonisolated public static let housingInset: CGFloat = 8

    nonisolated public static func height(isListOpen: Bool = true) -> CGFloat {
        canonicalHeight
    }

    // Scrubbing is previewed locally; `onSeek` is invoked once on release so the
    // audio stream is not torn down on every drag frame.
    @State private var isScrubbing: Bool = false
    @State private var scrubPreviewTime: TimeInterval = 0
    @State private var cursorBlink: Bool = true

    public init(
        currentTrackNumber: Int,
        totalTracksCount: Int,
        trackTitle: String,
        engineMode: OpticalEngineMode,
        isDriveSpunDown: Bool,
        isDiscDetected: Bool,
        ramCacheProgress: Double,
        reportedHardwareSpeedKBps: UInt16,
        reportedHardwareSpeedX: Double,
        formattedReadSpeed: String,
        isBuffering: Bool,
        playbackState: PlaybackState,
        currentTime: TimeInterval,
        duration: TimeInterval,
        formattedCurrentTime: String,
        directEntryBuffer: String,
        tracks: [AudioCDTrack] = [],
        cachedTrackIDs: Set<Int> = [],
        isChristmasTheme: Bool = false,
        isListOpen: Binding<Bool>? = nil,
        onSeek: @escaping (TimeInterval) -> Void,
        onSelectTrack: @escaping (Int) -> Void = { _ in }
    ) {
        self.currentTrackNumber = currentTrackNumber
        self.totalTracksCount = totalTracksCount
        self.trackTitle = trackTitle
        self.engineMode = engineMode
        self.isDriveSpunDown = isDriveSpunDown
        self.isDiscDetected = isDiscDetected
        self.ramCacheProgress = ramCacheProgress
        self.reportedHardwareSpeedKBps = reportedHardwareSpeedKBps
        self.reportedHardwareSpeedX = reportedHardwareSpeedX
        self.formattedReadSpeed = formattedReadSpeed
        self.isBuffering = isBuffering
        self.playbackState = playbackState
        self.currentTime = currentTime
        self.duration = duration
        self.formattedCurrentTime = formattedCurrentTime
        self.directEntryBuffer = directEntryBuffer
        self.tracks = tracks
        self.cachedTrackIDs = cachedTrackIDs
        self.isChristmasTheme = isChristmasTheme
        self.onSeek = onSeek
        self.onSelectTrack = onSelectTrack
    }

    private var activeTime: TimeInterval {
        isScrubbing ? scrubPreviewTime : currentTime
    }

    private var formattedElapsedTime: String {
        guard isScrubbing else { return formattedCurrentTime }
        let elapsed = max(0, Int(scrubPreviewTime))
        return String(format: "%02d:%02d", elapsed / 60, elapsed % 60)
    }

    private var effectiveDuration: TimeInterval {
        max(1.0, duration)
    }

    private var formattedRemainingTime: String {
        let remaining = max(0.0, effectiveDuration - activeTime)
        let mins = Int(remaining) / 60
        let secs = Int(remaining) % 60
        return String(format: "-%02d:%02d", mins, secs)
    }

    public var body: some View {
        ZStack {
            // Sage-Green Backlit LCD Glass, seated directly in the silver housing
            // (no dark cavity frame; see iTunesRecessedBevel below).
            ZStack(alignment: .bottom) {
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

                // Subtle diagonal specular glare across the top half of the glass
                VStack {
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.24),
                            Color.white.opacity(0.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 4.5))
                    Spacer()
                }

                // 3. LCD Screen Content Elements
                VStack(spacing: 0) {
                    // Primary rows, compacted to sit inside the 8pt silver housing.
                    VStack(spacing: 6) {
                        // Top Row: Track Badge | Mode Badge | Drive/RAM Status or Direct Entry Overlay
                        HStack(alignment: .center) {
                            // Track Badge
                            FadeLCDText(
                                text: trackBadgeText,
                                font: .system(size: 11, weight: .bold, design: .monospaced),
                                color: HiFiColors.lcdText,
                                alignment: .leading,
                                fadeInDuration: 0.45,
                                fadeOutDuration: 0.18
                            )

                            Spacer()

                            // Mode Badge
                            Text(engineModeBadgeText)
                                .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdText)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 2.5)
                                        .stroke(HiFiColors.lcdText, lineWidth: 1)
                                )

                            Spacer()

                            // Status Badge or Direct Entry Overlay
                            Group {
                                if !directEntryBuffer.isEmpty {
                                    HStack(spacing: 1) {
                                        Text("GOTO TRK \(directEntryBuffer)")
                                            .font(.system(size: 11, weight: .black, design: .monospaced))
                                        Text(cursorBlink ? "_" : " ")
                                            .font(.system(size: 11, weight: .black, design: .monospaced))
                                    }
                                    .foregroundStyle(HiFiColors.lcdText)
                                } else {
                                    FadeLCDText(
                                        text: driveStatusText,
                                        font: .system(size: 10, weight: .bold, design: .monospaced),
                                        color: HiFiColors.lcdText,
                                        alignment: .trailing,
                                        fadeInDuration: 0.95,
                                        fadeOutDuration: 0.20
                                    )
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 7)

                        // Center Row: Bold Track Title
                        HStack {
                            FadeLCDText(
                                text: centerTitleText,
                                font: .system(size: 14.5, weight: .bold, design: .monospaced),
                                color: HiFiColors.lcdText,
                                alignment: .leading,
                                fadeInDuration: 0.50,
                                fadeOutDuration: 0.18
                            )
                            Spacer()
                        }
                        .padding(.horizontal, 10)

                        // Bottom Row: Elapsed Time | iTunes 5 Diamond Scrubber | Remaining Time
                        HStack(spacing: 8) {
                            // Elapsed Time (scrub preview while dragging)
                            Text(formattedElapsedTime)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdText)
                                .frame(width: 44, alignment: .leading)

                            // iTunes 5 Timeline Scrubber with Diamond Thumb
                            timelineScrubberView

                            // Remaining Time
                            Text(formattedRemainingTime)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HiFiColors.lcdText)
                                .frame(width: 50, alignment: .trailing)
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 4)
                    }
                    .frame(height: Self.closedHeight - 8 - 2 * Self.housingInset)

                    // Permanently integrated 3-row retro track browser
                    LCDTrackBrowserView(tracks: tracks, currentTrackNumber: currentTrackNumber,
                                        cachedTrackIDs: cachedTrackIDs, isPlaying: playbackState == .playing,
                                        onSelectTrack: onSelectTrack)
                        .equatable()
                        .frame(height: Self.listExtraHeight)
                }
                .frame(maxHeight: .infinity, alignment: .top)

                // Integrated Thin RAM Cache Progress Line at Bottom Edge
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(HiFiColors.lcdTrackGroove.opacity(0.5))
                            .frame(height: 2)

                        if (engineMode != .standard || ramCacheProgress > 0) && isDiscDetected {
                            Rectangle()
                                .fill(HiFiColors.lcdRamProgress)
                                .frame(width: geo.size.width * CGFloat(min(1.0, max(0.0, ramCacheProgress))), height: 2)
                        }
                    }
                    .frame(height: 2)
                }
                .frame(height: 2)
                .clipShape(RoundedRectangle(cornerRadius: 2))
            }
            .lcdBacklightDimmed(!isDiscDetected, shape: RoundedRectangle(cornerRadius: 4.5))
            .iTunesRecessedBevel(RoundedRectangle(cornerRadius: 4.5))
        }
        .frame(maxHeight: Self.canonicalHeight)
        .task(id: !directEntryBuffer.isEmpty) {
            guard !directEntryBuffer.isEmpty else {
                cursorBlink = true
                return
            }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(450))
                } catch {
                    break
                }
                cursorBlink.toggle()
            }
        }
    }

    // MARK: - Subview Helpers

    private var trackBadgeText: String {
        if totalTracksCount > 0 {
            let trk = max(1, currentTrackNumber + 1)
            return String(format: "TRK %02d/%02d", trk, totalTracksCount)
        } else {
            return "TRK --/--"
        }
    }

    private var engineModeBadgeText: String {
        switch engineMode {
        case .standard: return "STD"
        case .hiFi: return "HI-FI"
        case .ultraHiFi: return "ULTRA"
        }
    }

    private var driveStatusText: String {
        if !isDiscDetected {
            return "NO DISC"
        }
        return "16-bit / 44.1 kHz"
    }

    private var centerTitleText: String {
        if totalTracksCount == 0 {
            return "INSERT AUDIO COMPACT DISC"
        }
        if isBuffering {
            return "BUFFERING DATA…"
        }
        if playbackState == .stopped && trackTitle.isEmpty {
            return "READY FOR PLAYBACK"
        }
        return trackTitle.isEmpty ? "TRACK \(currentTrackNumber + 1)" : trackTitle
    }

    // MARK: - Embedded Track Browser

    // MARK: - iTunes 5 Scrubber with Diamond Thumb

    private var timelineScrubberView: some View {
        GeometryReader { geo in
            let trackWidth = max(10, geo.size.width)
            let progressFraction = min(1.0, max(0.0, activeTime / effectiveDuration))
            let thumbX = progressFraction * trackWidth

            ZStack(alignment: .leading) {
                // Groove Track
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(HiFiColors.lcdTrackGroove)
                    .frame(height: 4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 1.5)
                            .stroke(Color.black.opacity(0.15), lineWidth: 0.5)
                    )

                // Filled Elapsed Bar
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(HiFiColors.lcdTrackFill)
                    .frame(width: max(0, thumbX), height: 4)

                // Classic iTunes Diamond Scrubber Thumb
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
                    .frame(width: 10, height: 10)
                    .overlay(
                        DiamondShape()
                            .stroke(Color(red: 0.2, green: 0.25, blue: 0.18), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.35), radius: 1.5, x: 0, y: 1)
                    .offset(x: max(0, min(trackWidth - 10, thumbX - 5)))
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                // Local coordinates are inverse-transformed by SwiftUI when the deck scales.
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        // Preview only: no seek (and no stream teardown) per frame.
                        isScrubbing = true
                        let clampedX = max(0, min(trackWidth, value.location.x))
                        scrubPreviewTime = (clampedX / trackWidth) * effectiveDuration
                    }
                    .onEnded { value in
                        let clampedX = max(0, min(trackWidth, value.location.x))
                        scrubPreviewTime = (clampedX / trackWidth) * effectiveDuration
                        // Commit exactly one seek on release.
                        onSeek(scrubPreviewTime)
                        isScrubbing = false
                    }
            )
        }
        .frame(height: 18)
    }
}

private struct LCDTrackBrowserView: View, Equatable {
    let tracks: [AudioCDTrack]
    let currentTrackNumber: Int
    let cachedTrackIDs: Set<Int>
    let isPlaying: Bool
    // The parent supplies an action targeting the same controller for this view's lifetime.
    let onSelectTrack: (Int) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tracks == rhs.tracks && lhs.currentTrackNumber == rhs.currentTrackNumber &&
        lhs.cachedTrackIDs == rhs.cachedTrackIDs && lhs.isPlaying == rhs.isPlaying
    }

    var body: some View {
        VStack(spacing: 0) {
            // Etched divider separating the browser from the transport rows
            Rectangle()
                .fill(HiFiColors.lcdText.opacity(0.35))
                .frame(height: 1)
                .padding(.horizontal, 8)
                .padding(.top, 2)
                .padding(.bottom, 3)

            if tracks.isEmpty {
                Text("NO TRACKS")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(HiFiColors.lcdTextDim)
                    .frame(maxWidth: .infinity,
                           maxHeight: RetroLCDDisplayView.listRowHeight * CGFloat(RetroLCDDisplayView.listVisibleRows))
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(tracks.indices, id: \.self) { index in
                                lcdTrackRow(index: index)
                                    .id(index)
                            }
                        }
                    }
                    .scrollIndicators(.never)
                    .frame(height: RetroLCDDisplayView.listRowHeight * CGFloat(RetroLCDDisplayView.listVisibleRows))
                    .onAppear { proxy.scrollTo(currentTrackNumber, anchor: .center) }
                    .onChange(of: currentTrackNumber) { _, newIndex in
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(newIndex, anchor: .center)
                        }
                    }
                }
                .padding(.horizontal, 6)
            }

            Spacer(minLength: 0)
        }
    }

    private func lcdTrackRow(index: Int) -> some View {
        let track = tracks[index]
        let isActive = index == currentTrackNumber
        let isCached = cachedTrackIDs.contains(track.trackNumber)
        // Active row is rendered in classic inverse-video LCD segments.
        let ink = isActive ? HiFiColors.lcdGlassTop : HiFiColors.lcdText

        return HStack(spacing: 8) {
            Text(String(format: "%02d", track.trackNumber))
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .frame(width: 18, alignment: .leading)

            Text(track.title.isEmpty ? "TRACK \(track.trackNumber)" : track.title)
                .font(.system(size: 11, weight: isActive ? .heavy : .semibold, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            if isCached {
                Text("RAM")
                    .font(.system(size: 8, weight: .heavy, design: .monospaced))
                    .padding(.horizontal, 3)
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(ink, lineWidth: 0.8))
            }

            if isActive && isPlaying {
                Text("▶")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
            }

            Text(track.formattedDuration)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .frame(width: 40, alignment: .trailing)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 6)
        .frame(height: RetroLCDDisplayView.listRowHeight)
        .background(
            RoundedRectangle(cornerRadius: 2.5)
                .fill(isActive ? HiFiColors.lcdText.opacity(0.88) : Color.clear)
                .padding(.vertical, 1.5)
        )
        .contentShape(Rectangle())
        .onTapGesture { onSelectTrack(index) }
    }

}
