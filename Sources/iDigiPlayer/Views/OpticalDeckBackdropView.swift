import SwiftUI
import AppKit
import QuartzCore

/// Renders the active Optical CD Deck window backdrop according to the user's selected preset
/// or custom Color Wheel / image configuration, keeping animated presets isolated on low-CPU
/// Core Animation layers that pause automatically when the app loses focus or is hidden.
struct OpticalDeckBackdropView: View, Equatable {
    let preset: OpticalDeckBackgroundPreset
    let customMode: OpticalCustomBackgroundMode
    let customColor: OpticalBackdropColor
    let customImage: NSImage?
    let customImageFit: OpticalCustomImageFitMode
    let customImageDimming: Double
    let activeAlbumBackdrop: NSImage?
    let rainfallCovers: [CGImage]
    let rainfallDiscs: [CGImage]
    let rainfallVersion: Int
    var isChristmasTheme: Bool = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.preset == rhs.preset &&
        lhs.customMode == rhs.customMode &&
        lhs.customColor == rhs.customColor &&
        lhs.customImage === rhs.customImage &&
        lhs.customImageFit == rhs.customImageFit &&
        abs(lhs.customImageDimming - rhs.customImageDimming) < 0.005 &&
        lhs.activeAlbumBackdrop === rhs.activeAlbumBackdrop &&
        lhs.rainfallVersion == rhs.rainfallVersion &&
        lhs.isChristmasTheme == rhs.isChristmasTheme
    }

    var body: some View {
        ZStack {
            substrateLayer

            switch preset {
            case .default:
                ambientAlbumOverlay
                slateVignetteOverlay
            case .christmas:
                christmasAmbientGlow
                // When the global Christmas Theme is active, WindowSnowfallOverlayView
                // already handles snowfall across the whole window in one single CADisplayLink.
                if !isChristmasTheme {
                    OpticalAnimatedBackdropView(
                        mode: .christmasSnow,
                        rainfallCovers: [],
                        rainfallDiscs: [],
                        rainfallVersion: 0
                    )
                    .allowsHitTesting(false)
                    .ignoresSafeArea()
                }
            case .albumRainfall:
                OpticalAnimatedBackdropView(
                    mode: .albumRainfall,
                    rainfallCovers: rainfallCovers,
                    rainfallDiscs: rainfallDiscs,
                    rainfallVersion: rainfallVersion
                )
                .allowsHitTesting(false)
                .ignoresSafeArea()
                slateVignetteOverlay
            case .custom:
                customContentOverlay
            }

            // Shared pre-rendered 96x96 scanline tile + top titlebar shadow fade.
            topShadowFade
                .overlay {
                    ScanlineTileTexture.image
                        .resizable(resizingMode: .tile)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .ignoresSafeArea()
        }
        .allowsHitTesting(false)
    }

    // MARK: - Substrates

    @ViewBuilder
    private var substrateLayer: some View {
        switch preset {
        case .default:
            LinearGradient(
                colors: [Color(white: 0.32), Color(white: 0.23), Color(white: 0.29), Color(white: 0.19)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

        case .christmas:
            LinearGradient(
                colors: [
                    Color(red: 0.36, green: 0.06, blue: 0.09),
                    Color(red: 0.23, green: 0.04, blue: 0.06),
                    Color(red: 0.29, green: 0.05, blue: 0.08),
                    Color(red: 0.12, green: 0.02, blue: 0.03)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

        case .albumRainfall:
            LinearGradient(
                colors: [
                    Color(red: 0.10, green: 0.11, blue: 0.13),
                    Color(red: 0.06, green: 0.07, blue: 0.09),
                    Color(red: 0.08, green: 0.09, blue: 0.11),
                    Color(red: 0.04, green: 0.045, blue: 0.055)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

        case .custom:
            if customMode == .color {
                LinearGradient(
                    colors: customColor.harmonizedGradientColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()
            } else {
                Color(white: 0.08)
                    .ignoresSafeArea()
            }
        }
    }

    // MARK: - Preset Overlays

    private var ambientAlbumOverlay: some View {
        let coverToken = activeAlbumBackdrop.map { ObjectIdentifier($0) }
        return ZStack {
            if let albumCoverBackdrop = activeAlbumBackdrop {
                Image(nsImage: albumCoverBackdrop)
                    .resizable()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(0.30)
                    .id(coverToken)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 1.0), value: coverToken)
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    private var slateVignetteOverlay: some View {
        RadialGradient(
            colors: [
                Color(red: 0x1E / 255, green: 0x22 / 255, blue: 0x28 / 255).opacity(0.18),
                Color(red: 0x0E / 255, green: 0x10 / 255, blue: 0x13 / 255).opacity(0.38)
            ],
            center: UnitPoint(x: 0.5, y: 0.55),
            startRadius: 60,
            endRadius: 820
        )
        .ignoresSafeArea()
    }

    private var christmasAmbientGlow: some View {
        ZStack {
            RadialGradient(
                colors: [
                    Color(red: 0.72, green: 0.14, blue: 0.16).opacity(0.28),
                    Color(red: 0.35, green: 0.04, blue: 0.06).opacity(0.18),
                    Color(red: 0.08, green: 0.01, blue: 0.02).opacity(0.45)
                ],
                center: UnitPoint(x: 0.5, y: 0.48),
                startRadius: 40,
                endRadius: 760
            )
            RadialGradient(
                colors: [
                    Color(red: 1.0, green: 0.78, blue: 0.42).opacity(0.10),
                    .clear
                ],
                center: UnitPoint(x: 0.5, y: 0.18),
                startRadius: 10,
                endRadius: 340
            )
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private var customContentOverlay: some View {
        switch customMode {
        case .color:
            let edgeOpacity = customColor.luminance > 0.55 ? 0.30 : 0.38
            RadialGradient(
                colors: [
                    Color.white.opacity(customColor.luminance < 0.25 ? 0.06 : 0.02),
                    Color.black.opacity(edgeOpacity)
                ],
                center: UnitPoint(x: 0.5, y: 0.52),
                startRadius: 60,
                endRadius: 820
            )
            .ignoresSafeArea()

        case .image:
            ZStack {
                if let customImage {
                    GeometryReader { geo in
                        Image(nsImage: customImage)
                            .resizable()
                            .aspectRatio(contentMode: customImageFit == .fill ? .fill : .fit)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                    }
                    .ignoresSafeArea()

                    if customImageDimming > 0.005 {
                        Color.black.opacity(customImageDimming)
                            .ignoresSafeArea()
                    }
                } else {
                    LinearGradient(
                        colors: [Color(white: 0.22), Color(white: 0.14)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .ignoresSafeArea()
                }

                RadialGradient(
                    colors: [.clear, Color.black.opacity(0.34)],
                    center: UnitPoint(x: 0.5, y: 0.52),
                    startRadius: 120,
                    endRadius: 840
                )
                .ignoresSafeArea()
            }
        }
    }

    private var topShadowFade: some View {
        VStack {
            LinearGradient(
                colors: [Color.black.opacity(0.26), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 56)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Low-CPU Core Animation Backdrop Host

private enum OpticalAnimatedBackdropMode: Equatable {
    case christmasSnow
    case albumRainfall
}

private struct OpticalAnimatedBackdropView: NSViewRepresentable {
    let mode: OpticalAnimatedBackdropMode
    let rainfallCovers: [CGImage]
    let rainfallDiscs: [CGImage]
    let rainfallVersion: Int

    func makeNSView(context: Context) -> BackdropCanvasNSView {
        BackdropCanvasNSView()
    }

    func updateNSView(_ view: BackdropCanvasNSView, context: Context) {
        view.configure(
            mode: mode,
            covers: rainfallCovers,
            discs: rainfallDiscs,
            rainfallVersion: rainfallVersion
        )
    }

    static func dismantleNSView(_ view: BackdropCanvasNSView, coordinator: ()) {
        view.stop()
    }

    final class BackdropCanvasNSView: NSView {
        private var mode: OpticalAnimatedBackdropMode?
        private var frameLink: CADisplayLink?
        private var lastTimestamp: CFTimeInterval?
        private var elapsedTime: CGFloat = 0
        private var observers: [NSObjectProtocol] = []
        private var lastLayoutSize: CGSize = .zero

        private let containerLayer = CALayer()
        private let maskLayer = CAGradientLayer()

        // Album rainfall assets
        private var rainfallCovers: [CGImage] = []
        private var rainfallDiscs: [CGImage] = []
        private var appliedRainfallVersion: Int = -1
        private var nextCoverCursor: Int = 0
        private var nextDiscCursor: Int = 0
        private var assetMixCursor: Int = 0

        private struct Particle {
            let layer: CALayer
            let baseX: CGFloat
            let columnIndex: Int
            let plane: Int
            var y: CGFloat
            let width: CGFloat
            let height: CGFloat
            let speed: CGFloat
            let gapAbove: CGFloat
            let swayAmplitude: CGFloat
            let swayFrequency: CGFloat
            let swayPhase: CGFloat
            let cornerRadius: CGFloat
            let borderWidth: CGFloat
        }

        private var particles: [Particle] = []

        @MainActor private final class FrameTarget: NSObject {
            weak var view: BackdropCanvasNSView?
            @objc func tick(_ link: CADisplayLink) {
                view?.renderFrame()
            }
        }
        private let frameTarget = FrameTarget()

        override var isOpaque: Bool { false }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.backgroundColor = NSColor.clear.cgColor
            setupLayers()
            frameTarget.view = self
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func setupLayers() {
            guard let root = layer else { return }
            maskLayer.type = .axial
            maskLayer.startPoint = CGPoint(x: 0.5, y: 1.0)
            maskLayer.endPoint = CGPoint(x: 0.5, y: 0.0)
            maskLayer.colors = [
                NSColor.clear.cgColor,
                NSColor.white.cgColor,
                NSColor.white.cgColor,
                NSColor.clear.cgColor
            ]
            maskLayer.locations = [0.0, 0.05, 0.95, 1.0]
            maskLayer.actions = ["bounds": NSNull(), "position": NSNull()]

            containerLayer.masksToBounds = true
            containerLayer.mask = maskLayer
            containerLayer.actions = ["bounds": NSNull(), "position": NSNull()]
            root.addSublayer(containerLayer)
        }

        func configure(
            mode: OpticalAnimatedBackdropMode,
            covers: [CGImage],
            discs: [CGImage],
            rainfallVersion: Int
        ) {
            let modeChanged = self.mode != mode
            self.mode = mode

            if mode == .albumRainfall {
                let versionChanged = rainfallVersion != appliedRainfallVersion
                if versionChanged || modeChanged {
                    appliedRainfallVersion = rainfallVersion
                    rainfallCovers = covers
                    rainfallDiscs = discs
                    if !modeChanged {
                        refreshRainfallAssets()
                    }
                }
            }

            if modeChanged {
                lastLayoutSize = .zero
                rebuildParticles()
            }
            refreshDisplayLink()
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            containerLayer.frame = bounds
            maskLayer.frame = bounds
            if abs(lastLayoutSize.width - bounds.width) > 6 || abs(lastLayoutSize.height - bounds.height) > 6 {
                lastLayoutSize = bounds.size
                rebuildParticles()
            }
            CATransaction.commit()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            let scale = window?.backingScaleFactor ?? 2
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for p in particles {
                p.layer.contentsScale = scale
            }
            CATransaction.commit()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeObservers()
            if let window {
                let windowEvents: [Notification.Name] = [
                    NSWindow.didBecomeKeyNotification,
                    NSWindow.didResignKeyNotification,
                    NSWindow.didChangeOcclusionStateNotification,
                    NSWindow.didMiniaturizeNotification,
                    NSWindow.didDeminiaturizeNotification
                ]
                for name in windowEvents {
                    observers.append(NotificationCenter.default.addObserver(
                        forName: name,
                        object: window,
                        queue: .main
                    ) { [weak self] _ in
                        MainActor.assumeIsolated { self?.refreshDisplayLink() }
                    })
                }
            }
            let appEvents: [Notification.Name] = [
                NSApplication.didBecomeActiveNotification,
                NSApplication.didResignActiveNotification,
                NSApplication.didHideNotification,
                NSApplication.didUnhideNotification
            ]
            for name in appEvents {
                observers.append(NotificationCenter.default.addObserver(
                    forName: name,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refreshDisplayLink() }
                })
            }
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshDisplayLink() }
            })
            refreshDisplayLink()
        }

        func stop() {
            frameLink?.invalidate()
            frameLink = nil
            lastTimestamp = nil
            removeObservers()
        }

        private func removeObservers() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
                NSWorkspace.shared.notificationCenter.removeObserver(observer)
            }
            observers.removeAll()
        }

        private func refreshDisplayLink() {
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let visible = (window?.occlusionState.contains(.visible) == true)
                && (window?.isMiniaturized == false)
                && !NSApp.isHidden
            let focused = (mode == .christmasSnow) ? (NSApp.isActive && window?.isKeyWindow == true) : true
            let shouldRun = mode != nil && visible && focused && !reduceMotion

            if shouldRun && frameLink == nil {
                if mode == .christmasSnow && particles.isEmpty {
                    rebuildParticles()
                }
                lastTimestamp = nil
                let link = displayLink(target: frameTarget, selector: #selector(FrameTarget.tick(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 45)
                link.add(to: .main, forMode: .common)
                frameLink = link
            } else if !shouldRun && frameLink != nil {
                frameLink?.invalidate()
                frameLink = nil
                lastTimestamp = nil
                if mode == .christmasSnow {
                    // Remove snow particles when unfocused to save CPU & memory.
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    particles.forEach { $0.layer.removeFromSuperlayer() }
                    particles.removeAll(keepingCapacity: false)
                    CATransaction.commit()
                }
            }
        }

        // MARK: - Particle Builders

        private func rebuildParticles() {
            particles.forEach { $0.layer.removeFromSuperlayer() }
            particles.removeAll(keepingCapacity: true)

            guard let mode, bounds.width > 60, bounds.height > 60 else { return }

            switch mode {
            case .christmasSnow:
                buildSnowParticles()
            case .albumRainfall:
                buildAlbumRainfallParticles()
            }
        }

        private func buildSnowParticles() {
            let flakes = ChristmasSnowTextureCache.flakes
            guard !flakes.isEmpty else { return }
            let scale = window?.backingScaleFactor ?? 2
            let totalCount = min(32, max(16, Int(bounds.width / 26)))

            for idx in 0..<totalCount {
                let plane = idx % 2
                let flakeSize: CGFloat = plane == 0 ? CGFloat(6 + (idx % 3) * 2) : CGFloat(10 + (idx % 3) * 3)
                let speed: CGFloat = plane == 0 ? CGFloat(14 + (idx % 5) * 3) : CGFloat(24 + (idx % 5) * 4)
                let opacity: Float = plane == 0 ? 0.30 : 0.56
                let xRatio = CGFloat(((idx * 73 + 19) % 100)) / 100.0
                let baseX = 16 + xRatio * max(1, bounds.width - 32)
                let startY = CGFloat(((idx * 137 + 41) % Int(max(120, bounds.height + 60))))

                let flakeLayer = CALayer()
                flakeLayer.bounds = CGRect(x: 0, y: 0, width: flakeSize, height: flakeSize)
                flakeLayer.position = CGPoint(x: baseX, y: startY)
                flakeLayer.contents = flakes[idx % flakes.count]
                flakeLayer.contentsGravity = .resizeAspect
                flakeLayer.contentsScale = scale
                flakeLayer.opacity = opacity
                flakeLayer.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull()]

                containerLayer.addSublayer(flakeLayer)
                particles.append(Particle(
                    layer: flakeLayer,
                    baseX: baseX,
                    columnIndex: idx,
                    plane: plane,
                    y: startY,
                    width: flakeSize,
                    height: flakeSize,
                    speed: speed,
                    gapAbove: CGFloat(18 + (idx % 4) * 10),
                    swayAmplitude: plane == 0 ? 7 : 12,
                    swayFrequency: 0.65 + CGFloat(idx % 5) * 0.12,
                    swayPhase: CGFloat(idx) * 0.9,
                    cornerRadius: 0,
                    borderWidth: 0
                ))
            }
        }

        private func buildAlbumRainfallParticles() {
            let scale = window?.backingScaleFactor ?? 2
            let borderColor = NSColor.white.withAlphaComponent(0.09).cgColor

            struct PlaneSpec {
                let plane: Int
                let spacing: CGFloat
                let tileSize: CGFloat
                let baseSpeed: CGFloat
                let opacity: Float
                let cornerRadius: CGFloat
            }

            let specs = [
                PlaneSpec(plane: 0, spacing: 146, tileSize: 82, baseSpeed: 9, opacity: 0.16, cornerRadius: 5),
                PlaneSpec(plane: 1, spacing: 196, tileSize: 120, baseSpeed: 15, opacity: 0.26, cornerRadius: 7)
            ]

            for spec in specs {
                let colCount = max(4, Int((bounds.width / spec.spacing).rounded()) + 1)
                let edgeInset = spec.tileSize * 0.42
                let usableWidth = max(1, bounds.width - 2 * edgeInset)
                let stepX = usableWidth / CGFloat(max(1, colCount - 1))

                for col in 0..<colCount {
                    let isEdgeCol = (col == 0 || col == colCount - 1)
                    let jitterX: CGFloat = isEdgeCol ? 0 : CGFloat(((col * 37 + spec.plane * 19) % 17) - 8)
                    let centerX = edgeInset + CGFloat(col) * stepX + jitterX
                    let colSpeed = spec.baseSpeed + CGFloat((col * 13 + spec.plane * 7) % 5)

                    let startOffset = CGFloat((col * 47 + spec.plane * 67) % Int(spec.tileSize * 0.85))
                    var cursorY = bounds.height + spec.tileSize * 0.35 - startOffset

                    while cursorY > -spec.tileSize * 1.4 {
                        let gap = CGFloat(52 + ((col * 29 + particles.count * 17) % 68))
                        let tileLayer = CALayer()
                        tileLayer.bounds = CGRect(x: 0, y: 0, width: spec.tileSize, height: spec.tileSize)
                        tileLayer.position = CGPoint(x: centerX, y: cursorY)
                        tileLayer.masksToBounds = true
                        tileLayer.opacity = spec.opacity
                        tileLayer.contentsScale = scale
                        tileLayer.borderColor = borderColor
                        tileLayer.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull()]

                        let planeBorderWidth: CGFloat = spec.plane == 1 ? 1 : 0
                        applyRainfallAsset(
                            nextRainfallAsset(),
                            to: tileLayer,
                            cornerRadius: spec.cornerRadius,
                            borderWidth: planeBorderWidth
                        )

                        containerLayer.addSublayer(tileLayer)
                        particles.append(Particle(
                            layer: tileLayer,
                            baseX: centerX,
                            columnIndex: col,
                            plane: spec.plane,
                            y: cursorY,
                            width: spec.tileSize,
                            height: spec.tileSize,
                            speed: colSpeed,
                            gapAbove: gap,
                            swayAmplitude: 0,
                            swayFrequency: 0,
                            swayPhase: 0,
                            cornerRadius: spec.cornerRadius,
                            borderWidth: planeBorderWidth
                        ))

                        cursorY -= (spec.tileSize + gap)
                    }
                }
            }
        }

        private func refreshRainfallAssets() {
            guard mode == .albumRainfall, !particles.isEmpty, (!rainfallCovers.isEmpty || !rainfallDiscs.isEmpty) else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for p in particles {
                if p.layer.contents == nil {
                    applyRainfallAsset(
                        nextRainfallAsset(),
                        to: p.layer,
                        cornerRadius: p.cornerRadius,
                        borderWidth: p.borderWidth
                    )
                }
            }
            CATransaction.commit()
        }

        private func nextRainfallAsset() -> (image: CGImage, isDisc: Bool)? {
            let hasCovers = !rainfallCovers.isEmpty
            let hasDiscs = !rainfallDiscs.isEmpty
            guard hasCovers || hasDiscs else { return nil }

            let pickDisc: Bool
            if hasCovers && hasDiscs {
                pickDisc = (assetMixCursor % 9).isMultiple(of: 2)
                assetMixCursor &+= 1
            } else {
                pickDisc = hasDiscs
            }

            if pickDisc {
                let img = rainfallDiscs[nextDiscCursor % rainfallDiscs.count]
                nextDiscCursor = (nextDiscCursor + 1) % rainfallDiscs.count
                return (img, true)
            } else {
                let img = rainfallCovers[nextCoverCursor % rainfallCovers.count]
                nextCoverCursor = (nextCoverCursor + 1) % rainfallCovers.count
                return (img, false)
            }
        }

        private func applyRainfallAsset(
            _ asset: (image: CGImage, isDisc: Bool)?,
            to tileLayer: CALayer,
            cornerRadius: CGFloat,
            borderWidth: CGFloat
        ) {
            guard let asset else {
                tileLayer.contents = nil
                tileLayer.isHidden = true
                return
            }
            tileLayer.contents = asset.image
            tileLayer.isHidden = false
            if asset.isDisc {
                tileLayer.contentsGravity = .resizeAspect
                tileLayer.cornerRadius = 0
                tileLayer.borderWidth = 0
            } else {
                tileLayer.contentsGravity = .resizeAspectFill
                tileLayer.cornerRadius = cornerRadius
                tileLayer.borderWidth = borderWidth
            }
        }

        // MARK: - Per-Frame Update

        private func renderFrame() {
            guard let mode, !particles.isEmpty, bounds.height > 0 else { return }
            let now = CACurrentMediaTime()
            let dt: CGFloat
            if let last = lastTimestamp {
                dt = CGFloat(min(0.05, max(0, now - last)))
            } else {
                dt = 0
            }
            lastTimestamp = now
            guard dt > 0 else { return }
            elapsedTime += dt

            CATransaction.begin()
            CATransaction.setDisableActions(true)

            switch mode {
            case .christmasSnow:
                for idx in particles.indices {
                    particles[idx].y -= particles[idx].speed * dt
                    let halfH = particles[idx].height * 0.5
                    if particles[idx].y < -halfH - 8 {
                        particles[idx].y = bounds.height + halfH + particles[idx].gapAbove
                    }
                    let swayX = particles[idx].baseX + sin(elapsedTime * particles[idx].swayFrequency + particles[idx].swayPhase) * particles[idx].swayAmplitude
                    particles[idx].layer.position = CGPoint(x: swayX, y: particles[idx].y)
                }

            case .albumRainfall:
                var highestYByColumn: [Int: CGFloat] = [:]
                for idx in particles.indices {
                    particles[idx].y -= particles[idx].speed * dt
                    let key = particles[idx].plane * 1000 + particles[idx].columnIndex
                    highestYByColumn[key] = max(highestYByColumn[key] ?? -CGFloat.greatestFiniteMagnitude, particles[idx].y)
                }
                for idx in particles.indices {
                    let halfH = particles[idx].height * 0.5
                    if particles[idx].y < -halfH - 16 {
                        let key = particles[idx].plane * 1000 + particles[idx].columnIndex
                        let topY = highestYByColumn[key] ?? bounds.height
                        let resetY = max(bounds.height + halfH, topY + particles[idx].height + particles[idx].gapAbove)
                        particles[idx].y = resetY
                        highestYByColumn[key] = resetY
                        applyRainfallAsset(
                            nextRainfallAsset(),
                            to: particles[idx].layer,
                            cornerRadius: particles[idx].cornerRadius,
                            borderWidth: particles[idx].borderWidth
                        )
                    }
                    particles[idx].layer.position.y = particles[idx].y
                }
            }

            CATransaction.commit()
        }
    }
}

// MARK: - Miniature Preview Card Art for Settings

/// Renders a lightweight static preview thumbnail showing how the aluminum Optical CD Deck
/// sits over each background preset (used inside SettingsView's visual preset selector).
struct OpticalBackdropPresetPreviewTile: View {
    let preset: OpticalDeckBackgroundPreset
    let customMode: OpticalCustomBackgroundMode
    let customColor: OpticalBackdropColor
    let customImage: NSImage?
    let customImageFit: OpticalCustomImageFitMode
    let customImageDimming: Double
    var isChristmasTheme: Bool = false

    var body: some View {
        let metalTop = isChristmasTheme
            ? Color(red: 0.85, green: 0.32, blue: 0.34)
            : Color(white: 0.90)
        let metalBottom = isChristmasTheme
            ? Color(red: 0.68, green: 0.19, blue: 0.21)
            : Color(white: 0.74)
        let lcdTop = isChristmasTheme ? HiFiColors.christmasLcdGlassTop : HiFiColors.lcdGlassTop
        let lcdBottom = isChristmasTheme ? HiFiColors.christmasLcdGlassBottom : HiFiColors.lcdGlassBottom
        let bayGlow = isChristmasTheme ? HiFiColors.christmasBayReflection : HiFiColors.amberReflection

        ZStack {
            previewBackground

            Circle()
                .fill(
                    RadialGradient(
                        colors: [bayGlow.opacity(0.42), .clear],
                        center: .center,
                        startRadius: 2,
                        endRadius: 34
                    )
                )
                .frame(width: 68, height: 68)
                .offset(y: 4)

            // Stylized miniature B&O deck silhouette
            VStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(LinearGradient(colors: [metalTop, metalBottom], startPoint: .top, endPoint: .bottom))
                    .frame(width: 30, height: 11)
                    .overlay {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(LinearGradient(colors: [lcdTop, lcdBottom], startPoint: .top, endPoint: .bottom))
                            .padding(2)
                    }
                    .christmasSnowCap(isChristmasTheme, height: 3, cornerRadius: 2, seed: 1, horizontalInset: 0.5, topOffset: -1)

                RoundedRectangle(cornerRadius: 2.5)
                    .fill(LinearGradient(colors: [metalTop, metalBottom], startPoint: .top, endPoint: .bottom))
                    .frame(width: 30, height: 34)
                    .overlay(alignment: .top) {
                        ZStack {
                            Circle()
                                .fill(Color(white: 0.14))
                                .frame(width: 17, height: 17)
                            Circle()
                                .strokeBorder(Color(white: 0.85), lineWidth: 1.5)
                                .frame(width: 15, height: 15)
                            Circle()
                                .fill(Color(white: 0.78))
                                .frame(width: 6, height: 6)
                        }
                        .padding(.top, 3)
                    }
                    .overlay(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color(white: 0.16))
                            .frame(width: 22, height: 7)
                            .padding(.bottom, 3)
                    }
                    .christmasSnowCap(isChristmasTheme, height: 3, cornerRadius: 2.5, seed: 2, horizontalInset: 0.5, topOffset: -1)
            }
            .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
        }
        .clipped()
    }

    @ViewBuilder
    private var previewBackground: some View {
        switch preset {
        case .default:
            LinearGradient(
                colors: [Color(white: 0.32), Color(white: 0.21)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

        case .christmas:
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.42, green: 0.07, blue: 0.10), Color(red: 0.16, green: 0.02, blue: 0.04)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Canvas { context, size in
                    let points: [(CGFloat, CGFloat, CGFloat)] = [
                        (0.14, 0.20, 2.8), (0.82, 0.18, 2.4), (0.22, 0.65, 2.0),
                        (0.86, 0.56, 3.0), (0.12, 0.86, 2.5), (0.76, 0.84, 2.3),
                        (0.32, 0.35, 1.9), (0.70, 0.34, 1.9)
                    ]
                    for (rx, ry, r) in points {
                        let rect = CGRect(x: size.width * rx - r, y: size.height * ry - r, width: r * 2, height: r * 2)
                        context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.65)))
                    }
                }
            }

        case .albumRainfall:
            ZStack {
                Color(red: 0.07, green: 0.08, blue: 0.10)
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(red: 0.32, green: 0.52, blue: 0.72).opacity(0.55))
                    .frame(width: 14, height: 14)
                    .offset(x: -32, y: -16)
                Circle()
                    .fill(Color(red: 0.76, green: 0.56, blue: 0.28).opacity(0.55))
                    .frame(width: 14, height: 14)
                    .overlay(Circle().fill(Color(red: 0.07, green: 0.08, blue: 0.10)).frame(width: 3, height: 3))
                    .offset(x: -28, y: 18)
                Circle()
                    .fill(Color(red: 0.55, green: 0.36, blue: 0.65).opacity(0.55))
                    .frame(width: 15, height: 15)
                    .overlay(Circle().fill(Color(red: 0.07, green: 0.08, blue: 0.10)).frame(width: 3, height: 3))
                    .offset(x: 31, y: -12)
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(red: 0.72, green: 0.28, blue: 0.32).opacity(0.55))
                    .frame(width: 14, height: 14)
                    .offset(x: 30, y: 20)
            }

        case .custom:
            if customMode == .image, let customImage {
                GeometryReader { geo in
                    Image(nsImage: customImage)
                        .resizable()
                        .aspectRatio(contentMode: customImageFit == .fill ? .fill : .fit)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .overlay(Color.black.opacity(customImageDimming))
                }
            } else {
                LinearGradient(
                    colors: customColor.harmonizedGradientColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
    }
}
