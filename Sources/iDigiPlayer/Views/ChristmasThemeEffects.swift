import SwiftUI
import AppKit
import QuartzCore

/// Pre-rendered soft radial snowflake dot textures allocated once in memory.
enum ChristmasSnowTextureCache {
    static let flakes: [CGImage] = [
        makeFlake(pixelSize: 16),
        makeFlake(pixelSize: 24),
        makeFlake(pixelSize: 32)
    ].compactMap { $0 }

    private static func makeFlake(pixelSize: Int) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: pixelSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let colors = [
            CGColor(srgbRed: 1.0, green: 0.985, blue: 0.97, alpha: 0.94),
            CGColor(srgbRed: 0.96, green: 0.98, blue: 1.0, alpha: 0.42),
            CGColor(srgbRed: 0.94, green: 0.97, blue: 1.0, alpha: 0.0)
        ] as CFArray
        let locations: [CGFloat] = [0.0, 0.44, 1.0]
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) else {
            return nil
        }
        let center = CGPoint(x: CGFloat(pixelSize) * 0.5, y: CGFloat(pixelSize) * 0.5)
        ctx.drawRadialGradient(
            gradient,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: CGFloat(pixelSize) * 0.5,
            options: []
        )
        return ctx.makeImage()
    }
}

/// Generates static, natural snowdrift cap silhouettes that rest on the top edge of
/// buttons, LCD frames, aluminum housings, and album covers (both SwiftUI and AppKit).
enum SnowDriftPathBuilder {
    static func cgPath(
        width: CGFloat,
        height: CGFloat,
        cornerRadius: CGFloat,
        seed: Int,
        flipped: Bool
    ) -> CGPath {
        let path = CGMutablePath()
        let w = max(8, width)
        let h = max(3, height)
        let edgeInset = min(w * 0.14, max(1.5, cornerRadius * 0.42))
        let usableW = max(4, w - edgeInset * 2)

        // Deterministically vary drift bumps per seed so adjacent buttons feel organic.
        let moundCount = w < 64 ? 2 : (w < 190 ? 3 : 5)
        let phase = Double(abs(seed % 11)) * 0.63

        // Coordinate helper: top of snowdrift is at visual top, bottom edge ripples gently downward.
        func pt(_ x: CGFloat, _ yFromTop: CGFloat) -> CGPoint {
            CGPoint(x: x, y: flipped ? yFromTop : (h - yFromTop))
        }

        let leftX = edgeInset
        let rightX = w - edgeInset
        let topMidY: CGFloat = 0.0

        // Start on left tapered shoulder
        path.move(to: pt(leftX, h * 0.58))
        path.addQuadCurve(
            to: pt(leftX + min(8, usableW * 0.14), topMidY + h * 0.10),
            control: pt(leftX, topMidY)
        )

        // Gentle puffy top ridge across the width
        let topSteps = max(2, moundCount * 2)
        for i in 1...topSteps {
            let t = CGFloat(i) / CGFloat(topSteps)
            let prevT = CGFloat(i - 1) / CGFloat(topSteps)
            let midT = (t + prevT) * 0.5
            let x = leftX + usableW * t
            let ctrlX = leftX + usableW * midT
            let bump = CGFloat(0.5 + 0.5 * sin(Double(i) * 1.45 + phase))
            let y = i == topSteps ? h * 0.10 : h * (0.04 + 0.18 * (1.0 - bump))
            let ctrlY = h * (0.0 + 0.12 * bump)
            path.addQuadCurve(to: pt(x, y), control: pt(ctrlX, ctrlY))
        }

        // Right tapered shoulder
        path.addQuadCurve(
            to: pt(rightX, h * 0.58),
            control: pt(rightX, topMidY)
        )

        // Rippling underside snow shelf curving back to the left edge
        for i in stride(from: topSteps - 1, through: 0, by: -1) {
            let t = CGFloat(i) / CGFloat(topSteps)
            let prevT = CGFloat(i + 1) / CGFloat(topSteps)
            let midT = (t + prevT) * 0.5
            let x = i == 0 ? leftX : (leftX + usableW * t)
            let ctrlX = leftX + usableW * midT
            let drip = CGFloat(0.5 + 0.5 * cos(Double(i) * 1.85 + phase))
            let y = i == 0 ? h * 0.58 : h * (0.58 + 0.38 * drip)
            let ctrlY = h * (0.66 + 0.34 * (1.0 - drip))
            path.addQuadCurve(to: pt(x, y), control: pt(ctrlX, ctrlY))
        }

        path.closeSubpath()
        return path
    }
}

/// Flat-top, wavy-bottom snow shelf designed to be clipped by a button's own shape
/// (`Circle`, `Capsule`, `UnevenRoundedRectangle`, or `RoundedRectangle`) so snow hugs
/// curved shoulders and circular domes without overhanging corners.
struct FittedButtonSnowCapShape: Shape {
    let seed: Int

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = max(4, rect.width)
        let h = max(2, rect.height)
        let phase = Double(abs(seed % 11)) * 0.71
        let waves = w < 44 ? 2 : (w < 100 ? 3 : 4)
        let steps = waves * 2

        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: w, y: 0))
        path.addLine(to: CGPoint(x: w, y: h * 0.72))

        for i in stride(from: steps - 1, through: 0, by: -1) {
            let t = CGFloat(i) / CGFloat(steps)
            let prevT = CGFloat(i + 1) / CGFloat(steps)
            let midT = (t + prevT) * 0.5
            let x = w * t
            let ctrlX = w * midT
            let wave = CGFloat(0.5 + 0.5 * sin(Double(i) * 1.65 + phase))
            let y = i == 0 ? h * 0.72 : h * (0.58 + 0.40 * wave)
            let ctrlY = h * (0.62 + 0.38 * (1.0 - wave))
            path.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: ctrlX, y: ctrlY))
        }

        path.closeSubpath()
        return path
    }
}

struct FittedButtonSnowCapView<S: Shape>: View {
    let shape: S
    let height: CGFloat
    let seed: Int

    var body: some View {
        let capShape = FittedButtonSnowCapShape(seed: seed)
        VStack(spacing: 0) {
            capShape
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white,
                            Color(red: 0.93, green: 0.97, blue: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    capShape.stroke(
                        Color(red: 0.70, green: 0.83, blue: 0.94).opacity(0.60),
                        lineWidth: 0.55
                    )
                )
                .frame(height: height)
                .shadow(color: Color.black.opacity(0.20), radius: 0.8, x: 0, y: 0.6)

            Spacer(minLength: 0)
        }
        .clipShape(shape)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct SnowDriftCapShape: Shape {
    let cornerRadius: CGFloat
    let seed: Int

    func path(in rect: CGRect) -> Path {
        let cg = SnowDriftPathBuilder.cgPath(
            width: rect.width,
            height: rect.height,
            cornerRadius: cornerRadius,
            seed: seed,
            flipped: true
        )
        return Path(cg)
    }
}

struct SnowDriftCapView: View {
    let height: CGFloat
    let cornerRadius: CGFloat
    let seed: Int

    var body: some View {
        let shape = SnowDriftCapShape(cornerRadius: cornerRadius, seed: seed)
        shape
            .fill(
                LinearGradient(
                    colors: [
                        Color.white,
                        Color(red: 0.94, green: 0.97, blue: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(
                shape.stroke(
                    Color(red: 0.72, green: 0.84, blue: 0.94).opacity(0.65),
                    lineWidth: 0.6
                )
            )
            .shadow(color: Color.black.opacity(0.24), radius: 1.5, x: 0, y: 1)
            .frame(height: height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct ChristmasSnowCapModifier: ViewModifier {
    let enabled: Bool
    let height: CGFloat
    let cornerRadius: CGFloat
    let seed: Int
    let horizontalInset: CGFloat
    let topOffset: CGFloat

    func body(content: Content) -> some View {
        if enabled {
            content.overlay(alignment: .top) {
                SnowDriftCapView(height: height, cornerRadius: cornerRadius, seed: seed)
                    .padding(.horizontal, horizontalInset)
                    .offset(y: topOffset)
            }
        } else {
            content
        }
    }
}

extension View {
    /// Places a lightweight static snowdrift cap along the top edge of solid controls,
    /// frames, or artwork when the Christmas theme is active.
    func christmasSnowCap(
        _ enabled: Bool,
        height: CGFloat = 9,
        cornerRadius: CGFloat = 6,
        seed: Int = 0,
        horizontalInset: CGFloat = 1,
        topOffset: CGFloat = -2.5
    ) -> some View {
        modifier(
            ChristmasSnowCapModifier(
                enabled: enabled,
                height: height,
                cornerRadius: cornerRadius,
                seed: seed,
                horizontalInset: horizontalInset,
                topOffset: topOffset
            )
        )
    }
}

/// Focus-aware window-wide snowfall particle overlay.
/// Automatically removes all falling snow particles and stops its display link
/// whenever the app or window loses focus, is occluded, minimized, or hidden.
struct WindowSnowfallOverlayView: NSViewRepresentable {
    let isEnabled: Bool

    func makeNSView(context: Context) -> SnowfallNSView {
        SnowfallNSView()
    }

    func updateNSView(_ view: SnowfallNSView, context: Context) {
        view.setEnabled(isEnabled)
    }

    static func dismantleNSView(_ view: SnowfallNSView, coordinator: ()) {
        view.teardown()
    }

    final class SnowfallNSView: NSView {
        private var isEnabled: Bool = false
        private var frameLink: CADisplayLink?
        private var lastTimestamp: CFTimeInterval?
        private var elapsedTime: CGFloat = 0
        private var observers: [NSObjectProtocol] = []
        private var lastLayoutSize: CGSize = .zero

        private let containerLayer = CALayer()

        private struct Flake {
            let layer: CALayer
            let baseX: CGFloat
            var y: CGFloat
            let size: CGFloat
            let speed: CGFloat
            let gapAbove: CGFloat
            let swayAmplitude: CGFloat
            let swayFrequency: CGFloat
            let swayPhase: CGFloat
        }

        private var flakes: [Flake] = []

        @MainActor private final class FrameTarget: NSObject {
            weak var view: SnowfallNSView?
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
            containerLayer.masksToBounds = true
            containerLayer.actions = ["bounds": NSNull(), "position": NSNull()]
            layer?.addSublayer(containerLayer)
            frameTarget.view = self
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func setEnabled(_ enabled: Bool) {
            guard isEnabled != enabled else {
                refreshFocusState()
                return
            }
            isEnabled = enabled
            refreshFocusState()
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            containerLayer.frame = bounds
            CATransaction.commit()

            if abs(lastLayoutSize.width - bounds.width) > 10 || abs(lastLayoutSize.height - bounds.height) > 10 {
                lastLayoutSize = bounds.size
                if frameLink != nil {
                    rebuildParticles()
                }
            }
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            let scale = window?.backingScaleFactor ?? 2
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for flake in flakes {
                flake.layer.contentsScale = scale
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
                        MainActor.assumeIsolated { self?.refreshFocusState() }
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
                    MainActor.assumeIsolated { self?.refreshFocusState() }
                })
            }

            observers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshFocusState() }
            })

            refreshFocusState()
        }

        func teardown() {
            stopAndClearParticles()
            removeObservers()
        }

        private func removeObservers() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
                NSWorkspace.shared.notificationCenter.removeObserver(observer)
            }
            observers.removeAll()
        }

        private func refreshFocusState() {
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let isFocused = isEnabled
                && NSApp.isActive
                && (window?.isKeyWindow == true)
                && (window?.occlusionState.contains(.visible) == true)
                && (window?.isMiniaturized == false)
                && !NSApp.isHidden
                && !reduceMotion

            if isFocused {
                if flakes.isEmpty {
                    rebuildParticles()
                }
                if frameLink == nil {
                    lastTimestamp = nil
                    let link = displayLink(target: frameTarget, selector: #selector(FrameTarget.tick(_:)))
                    link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 45)
                    link.add(to: .main, forMode: .common)
                    frameLink = link
                }
            } else {
                // Remove all snow particles and stop the display link whenever unfocused.
                stopAndClearParticles()
            }
        }

        private func stopAndClearParticles() {
            frameLink?.invalidate()
            frameLink = nil
            lastTimestamp = nil
            if !flakes.isEmpty {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                flakes.forEach { $0.layer.removeFromSuperlayer() }
                CATransaction.commit()
                flakes.removeAll(keepingCapacity: false)
            }
        }

        private func rebuildParticles() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            flakes.forEach { $0.layer.removeFromSuperlayer() }
            flakes.removeAll(keepingCapacity: true)

            let textures = ChristmasSnowTextureCache.flakes
            guard !textures.isEmpty, bounds.width > 60, bounds.height > 60 else {
                CATransaction.commit()
                return
            }

            let scale = window?.backingScaleFactor ?? 2
            let targetCount = min(44, max(22, Int((bounds.width * bounds.height) / 18_500)))

            for idx in 0..<targetCount {
                let plane = idx % 2
                let variant = CGFloat(idx % 3)
                let flakeSize: CGFloat = plane == 0 ? (5.0 + variant * 2.0) : (8.0 + variant * 2.5)
                let speed: CGFloat = plane == 0 ? CGFloat(18 + (idx % 5) * 3) : CGFloat(30 + (idx % 5) * 4)
                let opacity: Float = plane == 0 ? 0.36 : 0.68
                let xRatio = CGFloat(((idx * 79 + 23) % 100)) / 100.0
                let baseX = 12 + xRatio * max(1, bounds.width - 24)
                let startY = CGFloat(((idx * 149 + 37) % Int(max(120, bounds.height + 60))))

                let flakeLayer = CALayer()
                flakeLayer.bounds = CGRect(x: 0, y: 0, width: flakeSize, height: flakeSize)
                flakeLayer.position = CGPoint(x: baseX, y: startY)
                flakeLayer.contents = textures[idx % textures.count]
                flakeLayer.contentsGravity = .resizeAspect
                flakeLayer.contentsScale = scale
                flakeLayer.opacity = opacity
                flakeLayer.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull()]

                containerLayer.addSublayer(flakeLayer)
                flakes.append(Flake(
                    layer: flakeLayer,
                    baseX: baseX,
                    y: startY,
                    size: flakeSize,
                    speed: speed,
                    gapAbove: CGFloat(14 + (idx % 5) * 8),
                    swayAmplitude: plane == 0 ? 8 : 13,
                    swayFrequency: 0.65 + CGFloat(idx % 5) * 0.12,
                    swayPhase: CGFloat(idx) * 0.85
                ))
            }
            CATransaction.commit()
        }

        private func renderFrame() {
            guard !flakes.isEmpty, bounds.height > 0 else { return }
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
            for idx in flakes.indices {
                flakes[idx].y -= flakes[idx].speed * dt
                let halfH = flakes[idx].size * 0.5
                if flakes[idx].y < -halfH - 8 {
                    flakes[idx].y = bounds.height + halfH + flakes[idx].gapAbove
                }
                let swayX = flakes[idx].baseX + sin(elapsedTime * flakes[idx].swayFrequency + flakes[idx].swayPhase) * flakes[idx].swayAmplitude
                flakes[idx].layer.position = CGPoint(x: swayX, y: flakes[idx].y)
            }
            CATransaction.commit()
        }
    }
}
