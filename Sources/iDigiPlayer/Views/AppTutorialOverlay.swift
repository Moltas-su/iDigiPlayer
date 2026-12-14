import SwiftUI

/// Identifies UI elements that can be spotlighted during the first-run tutorial.
public enum TutorialTargetID: Hashable, Sendable {
    case digitalAlbumBrowser
    case digitalSidebar
    case digitalTopRightCluster
    case digitalVolumeStrip
    case cdMainLCD
    case cdLeftWing
    case cdRightWing
    case cdControlDeck
    case cdModeButton
}

public struct TutorialTargetPreferenceKey: PreferenceKey {
    public static let defaultValue: [TutorialTargetID: Anchor<CGRect>] = [:]

    public static func reduce(
        value: inout [TutorialTargetID: Anchor<CGRect>],
        nextValue: () -> [TutorialTargetID: Anchor<CGRect>]
    ) {
        value.merge(nextValue()) { _, new in new }
    }
}

public extension View {
    /// Marks a view as a spotlight target for the interactive app tutorial.
    func tutorialTarget(_ id: TutorialTargetID) -> some View {
        anchorPreference(key: TutorialTargetPreferenceKey.self, value: .bounds) { [id: $0] }
    }
}

public enum TutorialStep: Int, CaseIterable, Identifiable, Sendable {
    case digitalWelcome
    case digitalAlbumGrid
    case digitalSidebar
    case digitalTopRightControls
    case digitalVolume
    case switchToCDDeck
    case cdMainLCD
    case cdLeftTimeline
    case cdRightScopeVolume
    case cdTransportControls
    case cdEngineModes
    case psThemes

    public var id: Int { rawValue }

    public var sectionTitle: String {
        if self == .psThemes { return "P.S." }
        return isCDDeckStep ? "CD DECK" : "DIGITAL LIBRARY"
    }

    public var isCDDeckStep: Bool {
        rawValue >= TutorialStep.cdMainLCD.rawValue
    }

    public var targetID: TutorialTargetID? {
        switch self {
        case .digitalWelcome, .switchToCDDeck, .psThemes:
            return nil
        case .digitalAlbumGrid:
            return .digitalAlbumBrowser
        case .digitalSidebar:
            return .digitalSidebar
        case .digitalTopRightControls:
            return .digitalTopRightCluster
        case .digitalVolume:
            return .digitalVolumeStrip
        case .cdMainLCD:
            return .cdMainLCD
        case .cdLeftTimeline:
            return .cdLeftWing
        case .cdRightScopeVolume:
            return .cdRightWing
        case .cdTransportControls:
            return .cdControlDeck
        case .cdEngineModes:
            return .cdModeButton
        }
    }

    public var title: String {
        switch self {
        case .digitalWelcome:
            return "Welcome to Digital Library"
        case .digitalAlbumGrid:
            return "Your Album & Music Browser"
        case .digitalSidebar:
            return "Playlists, Downloads & Play Stats"
        case .digitalTopRightControls:
            return "Albums, Tracks & Search"
        case .digitalVolume:
            return "Playback & Volume Control"
        case .switchToCDDeck:
            return "Switch to CD Deck"
        case .cdMainLCD:
            return "Main LCD, Track Time & Browser"
        case .cdLeftTimeline:
            return "Vertical Track Timeline"
        case .cdRightScopeVolume:
            return "Oscilloscope & Volume Displays"
        case .cdTransportControls:
            return "Tactile Controls & Keypad"
        case .cdEngineModes:
            return "CD Playback Modes"
        case .psThemes:
            return "P.S. — Themes"
        }
    }

    public var message: String {
        switch self {
        case .digitalWelcome:
            return "This is where your local music folders, mounted SMB shares, and Navidrome server library live. You can add music folders or connect a server anytime in Settings (⌘,)."
        case .digitalAlbumGrid:
            return "The main panel in the center displays your albums and tracks. Click any album cover to expand its tracklist inline, or double-click a track to start playing."
        case .digitalSidebar:
            return "Use the panel on the left to jump between All Music, Downloaded offline albums, Play Stats, and your custom Playlists."
        case .digitalTopRightControls:
            return "Switch between Albums and Tracks in the top-right corner, or search across artists, albums, and songs. The gear button above it opens Settings."
        case .digitalVolume:
            return "Drag or click the illuminated volume meter to adjust output level, click the speaker icon to mute, and use the LCD scrubber and buttons on the left to control playback."
        case .switchToCDDeck:
            return "Next, let's tour the physical Audio CD player. Open View → CD Deck in the macOS menu bar at the top of your screen (or press ⌘1) to continue."
        case .cdMainLCD:
            return "Welcome to CD Deck! The main LCD shows the active track, elapsed and remaining time with a scrubbable diamond timeline, drive/RAM status, and a 3-row track browser."
        case .cdLeftTimeline:
            return "On the left is the full-height track timeline. It shows your track's audio level waveform from top to bottom along with elapsed, total, and remaining time—drag the diamond thumb to seek."
        case .cdRightScopeVolume:
            return "On the right are two screens (DISP 1 & DISP 2). Switch each between SCOPE (live vertical oscilloscope—drag vertically for gain or click/drag WIN for time window) and VOL (volume, mute, balance, and output device). Tip: press ⌘T for the fullscreen visualizer."
        case .cdTransportControls:
            return "Use PLAY, PAUSE, and STOP to control playback, << / >> to skip tracks, SCAN to detect a mounted CD, EJECT to open the tray, and the number pad to jump straight to a track."
        case .cdEngineModes:
            return "Press MODE (or change it in Settings → Optical CD) to pick how discs play:\n• Standard (STD): Streams live from the CD with an 8-second buffer; the drive keeps spinning.\n• Hi-Fi (HI-FI): Caches the whole CD into RAM quietly at ~10× while playing, then spins the drive down to 0 RPM.\n• Ultra Hi-Fi (ULTRA): Rips the CD into RAM at max drive speed as fast as possible before spinning down to 0 RPM."
        case .psThemes:
            return "If you want to change themes, open Settings (⌘,), stay in General, and scroll down to the bottom under Themes. You can turn the Christmas theme on or off there—along with any future themes added down the road."
        }
    }

    public var primaryButtonTitle: String? {
        switch self {
        case .switchToCDDeck:
            return nil
        case .psThemes:
            return "Finish"
        default:
            return "OK"
        }
    }

    public var next: TutorialStep? {
        TutorialStep(rawValue: rawValue + 1)
    }

    public var previous: TutorialStep? {
        TutorialStep(rawValue: rawValue - 1)
    }
}

/// Manages first-run tutorial visibility, progression, and persistence.
@MainActor
public final class AppTutorialController: ObservableObject {
    public static let completedKey = "com.iDigiPlayer.hasCompletedTutorial"

    @Published public var isPresented: Bool = false
    @Published public var currentStep: TutorialStep = .digitalWelcome

    private let defaults: UserDefaults
    private var didCheckInitialLaunch = false

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var hasCompletedTutorial: Bool {
        defaults.bool(forKey: Self.completedKey)
    }

    public func startIfFirstLaunch(setPlayerMode: (AppPlayerMode) -> Void) {
        guard !didCheckInitialLaunch else { return }
        didCheckInitialLaunch = true
        guard !hasCompletedTutorial else { return }
        setPlayerMode(.digitalLibrary)
        currentStep = .digitalWelcome
        isPresented = true
    }

    public func replay(setPlayerMode: (AppPlayerMode) -> Void) {
        setPlayerMode(.digitalLibrary)
        currentStep = .digitalWelcome
        isPresented = true
    }

    public func advance() {
        if let next = currentStep.next {
            currentStep = next
        } else {
            complete()
        }
    }

    public func goBack(setPlayerMode: (AppPlayerMode) -> Void) {
        guard let previous = currentStep.previous else { return }
        if currentStep == .cdMainLCD && previous == .switchToCDDeck {
            setPlayerMode(.digitalLibrary)
        } else if previous.isCDDeckStep {
            setPlayerMode(.opticalCD)
        } else {
            setPlayerMode(.digitalLibrary)
        }
        currentStep = previous
    }

    public func skip() {
        complete()
    }

    public func complete() {
        defaults.set(true, forKey: Self.completedKey)
        isPresented = false
    }

    public func handlePlayerModeChange(_ newMode: AppPlayerMode) {
        guard isPresented else { return }
        if currentStep == .switchToCDDeck && newMode == .opticalCD {
            currentStep = .cdMainLCD
        } else if currentStep.isCDDeckStep && newMode == .digitalLibrary {
            currentStep = .switchToCDDeck
        }
    }
}

/// Pure geometry helper for positioning spotlight cutouts and the floating tutorial card cleanly inside the window.
public enum TutorialCardPlacement {
    public static func spotlightRect(
        for targetRect: CGRect,
        in containerSize: CGSize,
        outset: CGFloat = 4,
        edgeInset: CGFloat = 4
    ) -> CGRect {
        let expanded = targetRect.insetBy(dx: -outset, dy: -outset)
        let bounds = CGRect(origin: .zero, size: containerSize).insetBy(dx: edgeInset, dy: edgeInset)
        let clamped = expanded.intersection(bounds)
        return clamped.isNull ? expanded : clamped
    }

    public static func bestOrigin(
        containerSize: CGSize,
        cardSize: CGSize,
        targetRect: CGRect?,
        spotlightPadding: CGFloat = 4,
        cardGap: CGFloat = 14,
        edgeMargin: CGFloat = 16,
        topEdgeMargin: CGFloat = 34
    ) -> CGPoint {
        let maxX = max(edgeMargin, containerSize.width - cardSize.width - edgeMargin)
        let maxY = max(topEdgeMargin, containerSize.height - cardSize.height - edgeMargin)

        func clamp(_ point: CGPoint) -> CGPoint {
            CGPoint(
                x: min(maxX, max(edgeMargin, point.x)),
                y: min(maxY, max(topEdgeMargin, point.y))
            )
        }

        guard let targetRect else {
            return clamp(CGPoint(
                x: (containerSize.width - cardSize.width) / 2,
                y: (containerSize.height - cardSize.height) / 2
            ))
        }

        let padded = spotlightRect(for: targetRect, in: containerSize, outset: spotlightPadding)
        let rightSpace = containerSize.width - padded.maxX - edgeMargin - cardGap
        let leftSpace = padded.minX - edgeMargin - cardGap
        let belowSpace = containerSize.height - padded.maxY - edgeMargin - cardGap
        let aboveSpace = padded.minY - topEdgeMargin - cardGap

        let preferHorizontal = padded.height > padded.width * 1.15
        if preferHorizontal {
            if rightSpace >= cardSize.width {
                return clamp(CGPoint(x: padded.maxX + cardGap, y: padded.midY - cardSize.height / 2))
            }
            if leftSpace >= cardSize.width {
                return clamp(CGPoint(x: padded.minX - cardGap - cardSize.width, y: padded.midY - cardSize.height / 2))
            }
            if belowSpace >= cardSize.height {
                return clamp(CGPoint(x: padded.midX - cardSize.width / 2, y: padded.maxY + cardGap))
            }
            if aboveSpace >= cardSize.height {
                return clamp(CGPoint(x: padded.midX - cardSize.width / 2, y: padded.minY - cardGap - cardSize.height))
            }
        } else {
            if belowSpace >= cardSize.height {
                return clamp(CGPoint(x: padded.midX - cardSize.width / 2, y: padded.maxY + cardGap))
            }
            if aboveSpace >= cardSize.height {
                return clamp(CGPoint(x: padded.midX - cardSize.width / 2, y: padded.minY - cardGap - cardSize.height))
            }
            if rightSpace >= cardSize.width {
                return clamp(CGPoint(x: padded.maxX + cardGap, y: padded.midY - cardSize.height / 2))
            }
            if leftSpace >= cardSize.width {
                return clamp(CGPoint(x: padded.minX - cardGap - cardSize.width, y: padded.midY - cardSize.height / 2))
            }
        }

        return clamp(CGPoint(
            x: padded.midX - cardSize.width / 2,
            y: padded.midY - cardSize.height / 2
        ))
    }
}

/// Interactive spotlight + coachmark overlay shown on first launch or when replayed.
public struct AppTutorialOverlay: View {
    @ObservedObject var controller: AppTutorialController
    let targetAnchors: [TutorialTargetID: Anchor<CGRect>]
    let onSetPlayerMode: (AppPlayerMode) -> Void

    @State private var measuredCardSize: CGSize = CGSize(width: 320, height: 190)

    private var step: TutorialStep { controller.currentStep }

    private func resolvedCardWidth(for containerWidth: CGFloat) -> CGFloat {
        let preferred: CGFloat = step == .cdEngineModes ? 360 : 316
        return min(preferred, max(250, containerWidth - 32))
    }

    public init(
        controller: AppTutorialController,
        targetAnchors: [TutorialTargetID: Anchor<CGRect>],
        onSetPlayerMode: @escaping (AppPlayerMode) -> Void
    ) {
        self.controller = controller
        self.targetAnchors = targetAnchors
        self.onSetPlayerMode = onSetPlayerMode
    }

    public var body: some View {
        GeometryReader { proxy in
            let cardWidth = resolvedCardWidth(for: proxy.size.width)
            let targetRect: CGRect? = step.targetID.flatMap { id in
                targetAnchors[id].map { proxy[$0] }
            }
            let spotlightRect = targetRect.map {
                TutorialCardPlacement.spotlightRect(for: $0, in: proxy.size)
            }
            let origin = TutorialCardPlacement.bestOrigin(
                containerSize: proxy.size,
                cardSize: CGSize(width: cardWidth, height: measuredCardSize.height),
                targetRect: targetRect
            )

            ZStack(alignment: .topLeading) {
                SpotlightScrimShape(spotlightRect: spotlightRect, cornerRadius: 9)
                    .fill(Color.black.opacity(0.60), style: FillStyle(eoFill: true))
                    .contentShape(Rectangle())

                if let spotlightRect {
                    RoundedRectangle(cornerRadius: 9)
                        .stroke(Color.white.opacity(0.92), lineWidth: 2)
                        .shadow(color: Color.white.opacity(0.45), radius: 7)
                        .frame(width: spotlightRect.width, height: spotlightRect.height)
                        .offset(x: spotlightRect.minX, y: spotlightRect.minY)
                        .allowsHitTesting(false)
                }

                tutorialCard
                    .frame(width: cardWidth)
                    .background {
                        GeometryReader { cardGeo in
                            Color.clear
                                .onAppear { measuredCardSize = cardGeo.size }
                                .onChange(of: cardGeo.size) { _, newSize in
                                    measuredCardSize = newSize
                                }
                        }
                    }
                    .offset(x: origin.x, y: origin.y)
            }
            .animation(.easeInOut(duration: 0.22), value: step)
        }
        .ignoresSafeArea()
    }

    private var tutorialCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(step.sectionTitle)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(red: 0.80, green: 0.90, blue: 0.80))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.12), in: Capsule())

                Text("STEP \(step.rawValue + 1) OF \(TutorialStep.allCases.count)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.65))

                Spacer()

                Button("Skip") {
                    controller.skip()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.65))
            }

            Text(step.title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)

            Text(step.message)
                .font(.system(size: 12.5))
                .foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2.5)

            if step == .switchToCDDeck {
                HStack(spacing: 8) {
                    Image(systemName: "menubar.rectangle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 0.72, green: 0.92, blue: 0.75))
                    Text("Menu bar → View → CD Deck  (⌘1)")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color(red: 0.72, green: 0.92, blue: 0.75).opacity(0.45), lineWidth: 1)
                )
            }

            HStack {
                if step.previous != nil {
                    Button("Back") {
                        controller.goBack(setPlayerMode: onSetPlayerMode)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }

                Spacer()

                if let buttonTitle = step.primaryButtonTitle {
                    Button(buttonTitle) {
                        controller.advance()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Text("Waiting for CD Deck…")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.60))
                }
            }
            .padding(.top, 2)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(red: 0.12, green: 0.13, blue: 0.16).opacity(0.95))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.white.opacity(0.24), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.55), radius: 22, y: 10)
    }
}

private struct SpotlightScrimShape: Shape {
    let spotlightRect: CGRect?
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        if let spotlightRect {
            path.addRoundedRect(
                in: spotlightRect,
                cornerSize: CGSize(width: cornerRadius, height: cornerRadius)
            )
        }
        return path
    }
}
