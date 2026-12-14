//
//  SkeuomorphicStyles.swift
//  iDigiPlayer
//
//  Procedural skeuomorphic textures, gradients, shapes, and styles
//  inspired by Bang & Olufsen BeoSound industrial design and iTunes 5.
//

import SwiftUI
import AppKit

/// Real behind-window blur; foreground hardware and lighting remain fully opaque.
struct FrostedWindowBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> BackdropView {
        let view = BackdropView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        // Keep the glass consistent when playback continues in an inactive window.
        view.state = .active
        view.appearance = NSAppearance(named: .vibrantDark)
        return view
    }

    func updateNSView(_ nsView: BackdropView, context: Context) {}

    final class BackdropView: NSVisualEffectView {
        nonisolated(unsafe) private var fullScreenObservers: [NSObjectProtocol] = []

        deinit {
            for observer in fullScreenObservers {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            removeObservers()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeObservers()
            guard let window else { return }
            // Scope configuration to the player window, never the Settings scene.
            TrafficLightChromeConfigurator.configure(window: window)

            updateFullScreenState(isFullScreen: window.styleMask.contains(.fullScreen))

            let enterObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didEnterFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateFullScreenState(isFullScreen: true)
                }
            }
            let exitObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didExitFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateFullScreenState(isFullScreen: false)
                }
            }
            fullScreenObservers = [enterObserver, exitObserver]
        }

        private func removeObservers() {
            for observer in fullScreenObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            fullScreenObservers.removeAll()
        }

        private func updateFullScreenState(isFullScreen: Bool) {
            // PlayerWindowBackdropView paints an opaque metallic substrate over 100% of the
            // window, so keep the window opaque and the behind-window blur inactive in both
            // windowed and fullscreen modes to eliminate WindowServer blur/readback lag during resize.
            window?.isOpaque = true
            window?.backgroundColor = isFullScreen ? .black : NSColor(white: 0.23, alpha: 1.0)
            self.state = .inactive
            self.isHidden = true
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Configures the player window's borderless titlebar and seats glossy dark-glass circular
/// sockets behind the native traffic-light buttons so they remain crisp and visible on
/// brushed aluminum whether the window is active or unfocused.
@MainActor
enum TrafficLightChromeConfigurator {
    static func configure(window: NSWindow) {
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = true

        guard let closeBtn = window.standardWindowButton(.closeButton),
              let titlebarView = closeBtn.superview else {
            return
        }
        titlebarView.appearance = NSAppearance(named: .darkAqua)

        if let existing = titlebarView.subviews.first(where: { $0 is TrafficLightSocketsView }) as? TrafficLightSocketsView {
            existing.refreshSockets()
            return
        }

        let socketsView = TrafficLightSocketsView(frame: titlebarView.bounds)
        socketsView.autoresizingMask = [.width, .height]
        titlebarView.addSubview(socketsView, positioned: .below, relativeTo: closeBtn)
        socketsView.refreshSockets()
    }
}

private final class TrafficLightSocketsView: NSView {
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    private var socketLayers: [CAShapeLayer] = []
    private var rimLayers: [CAShapeLayer] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        for _ in 0..<3 {
            let socket = CAShapeLayer()
            socket.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull()]
            let rim = CAShapeLayer()
            rim.fillColor = nil
            rim.lineWidth = 0.75
            rim.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull(), "strokeColor": NSNull()]
            layer?.addSublayer(socket)
            layer?.addSublayer(rim)
            socketLayers.append(socket)
            rimLayers.append(rim)
        }
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
        observers.removeAll()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.didExitFullScreenNotification
        ]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshSockets() }
            }
        }
        refreshSockets()
    }

    override func layout() {
        super.layout()
        refreshSockets()
    }

    func refreshSockets() {
        guard let window, let superview else { return }
        if bounds != superview.bounds {
            frame = superview.bounds
        }
        let isFullScreen = window.styleMask.contains(.fullScreen)
        isHidden = isFullScreen
        guard !isFullScreen else { return }

        let isKey = window.isKeyWindow || window.isMainWindow
        let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (idx, type) in buttonTypes.enumerated() {
            guard idx < socketLayers.count, idx < rimLayers.count else { break }
            guard let btn = window.standardWindowButton(type), !btn.isHidden else {
                socketLayers[idx].isHidden = true
                rimLayers[idx].isHidden = true
                continue
            }
            socketLayers[idx].isHidden = false
            rimLayers[idx].isHidden = false

            let rect = btn.frame.insetBy(dx: -0.5, dy: -0.5)
            let path = CGPath(ellipseIn: rect, transform: nil)
            let socket = socketLayers[idx]
            socket.path = path
            socket.fillColor = NSColor(
                calibratedWhite: isKey ? 0.12 : 0.20,
                alpha: isKey ? 0.58 : 0.88
            ).cgColor
            socket.strokeColor = NSColor(calibratedWhite: 0.0, alpha: isKey ? 0.45 : 0.52).cgColor
            socket.lineWidth = 0.75

            let rimRect = rect.insetBy(dx: 0.75, dy: 0.75)
            rimLayers[idx].path = CGPath(ellipseIn: rimRect, transform: nil)
            rimLayers[idx].strokeColor = NSColor(
                calibratedWhite: 1.0,
                alpha: isKey ? 0.22 : 0.34
            ).cgColor
        }
        CATransaction.commit()
    }
}

enum ScanlineTileTexture {
    static let image: Image = {
        let size = NSSize(width: 96, height: 96)
        let context = CGContext(data: nil, width: 96, height: 96, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 0.015))
        for y in stride(from: 2, to: 96, by: 3) {
            context.fill(CGRect(x: 0, y: y, width: 96, height: 1))
        }
        let nsImage = NSImage(cgImage: context.makeImage()!, size: size)
        return Image(nsImage: nsImage)
    }()
}

enum AluminumGrainTileTexture {
    static let lightImage: Image = makeHorizontalTile(
        height: 96,
        strideBy: 3,
        lineHeight: 1,
        gray: 0,
        alpha: 0.025
    )

    static let darkImage: Image = makeHorizontalTile(
        height: 96,
        strideBy: 3,
        lineHeight: 1,
        gray: 1,
        alpha: 0.012
    )

    static let bridgeImage: Image = makeHorizontalTile(
        height: 96,
        strideBy: 2,
        lineHeight: 0.5,
        gray: 0,
        alpha: 0.035
    )

    private static func makeHorizontalTile(
        height: Int,
        strideBy: CGFloat,
        lineHeight: CGFloat,
        gray: CGFloat,
        alpha: CGFloat
    ) -> Image {
        let width = 64
        let size = NSSize(width: width, height: height)
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(gray: gray, alpha: alpha))
        for y in stride(from: CGFloat.zero, to: CGFloat(height), by: strideBy) {
            context.fill(CGRect(x: 0, y: y, width: CGFloat(width), height: lineHeight))
        }
        let nsImage = NSImage(cgImage: context.makeImage()!, size: size)
        return Image(nsImage: nsImage)
    }
}

// MARK: - Skeuomorphic Color Palette

public enum HiFiColors {
    // LCD Sage Green Backlit Display (iTunes 5 / Beo4 LCD)
    public static let lcdGlassTop = Color(red: 0.898, green: 0.925, blue: 0.843)     // #E5ECD7
    public static let lcdGlassBottom = Color(red: 0.808, green: 0.843, blue: 0.741)  // #CED7BD
    public static let christmasLcdGlassTop = Color(red: 0.745, green: 0.910, blue: 0.775)     // #BEE8C6
    public static let christmasLcdGlassBottom = Color(red: 0.595, green: 0.795, blue: 0.635)  // #98CBA2
    public static let lcdText = Color(red: 0.118, green: 0.149, blue: 0.102)         // #1E261A
    public static let lcdTextDim = Color(red: 0.353, green: 0.396, blue: 0.325)      // #5A6553
    public static let lcdTrackGroove = Color(red: 0.722, green: 0.765, blue: 0.647)  // #B8C3A4
    public static let lcdTrackFill = Color(red: 0.290, green: 0.353, blue: 0.235)    // #4A5A3C
    public static let lcdRamProgress = Color(red: 0.235, green: 0.345, blue: 0.196)  // #3C5832

    // B&O Anodized Aluminum Chassis & Dark Bay
    public static let chassisDark = Color(red: 0.082, green: 0.090, blue: 0.102)     // #15171A
    public static let chassisCharcoal = Color(red: 0.125, green: 0.133, blue: 0.149) // #202226
    public static let chassisBevel = Color(red: 0.180, green: 0.192, blue: 0.212)    // #2E3136
    public static let aluminumHighlight = Color(white: 0.95)
    public static let aluminumMid = Color(white: 0.78)
    public static let aluminumDark = Color(white: 0.62)

    // B&O Hardware Buttons
    public static let buttonCharcoal = Color(red: 0.137, green: 0.145, blue: 0.157)  // #232528
    public static let buttonFaceLight = Color(red: 0.176, green: 0.184, blue: 0.196) // #2D2F32
    public static let buttonBorder = Color(red: 0.090, green: 0.095, blue: 0.105)
    public static let buttonText = Color(red: 0.92, green: 0.93, blue: 0.95)

    // B&O Warm Amber Side Illumination + Christmas Pine Green Equivalents
    public static let amberGlowSoft = Color(red: 1.0, green: 0.702, blue: 0.278)     // #FFB347
    public static let amberGlowBright = Color(red: 1.0, green: 0.894, blue: 0.710)   // #FFE4B5

    static let lcdDownlight = Color(red: 0.85, green: 0.94, blue: 0.82)
    static let amberReflection = Color(red: 1, green: 0.75, blue: 0.35)
    static let christmasLcdDownlight = Color(red: 0.56, green: 0.98, blue: 0.66)
    static let christmasBayGlowSoft = Color(red: 0.18, green: 0.88, blue: 0.39)
    static let christmasBayReflection = Color(red: 0.24, green: 0.95, blue: 0.46)

    // B&O Spun Center Puck Specular Highlights (#F0F3F7, #9AA2AA, #FFFFFF, #8E959E)
    public static let puckHighlight1 = Color(red: 234/255, green: 239/255, blue: 245/255) // #EAEFF5
    public static let puckShadow1 = Color(red: 149/255, green: 157/255, blue: 167/255) // #959DA7
    public static let puckHighlight2 = Color(white: 1.0)                             // #FFFFFF
    public static let puckShadow2 = Color(red: 136/255, green: 144/255, blue: 154/255) // #88909A

    // LED Status Indicator
    public static let ledRed = Color(red: 0.98, green: 0.22, blue: 0.18)
    public static let ledAmber = Color(red: 1.0, green: 0.65, blue: 0.10)
    public static let ledGreen = Color(red: 0.20, green: 0.88, blue: 0.40)
}

// MARK: - iTunes 5 Diamond Scrubber Shape

public struct DiamondShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        path.closeSubpath()
        return path
    }
}

/// Large SwiftUI gradients can fall back to CPU shading in CALayer backing stores.
/// Bake these fixed palettes once; resize only the texture, never its pixel buffer.
/// Keep grain/scanlines separate so their spacing remains constant as the view grows.
enum SurfaceGradientTexture {
    static let silver = vertical([
        NSColor(srgbRed: 226/255, green: 230/255, blue: 236/255, alpha: 1),
        NSColor(srgbRed: 208/255, green: 214/255, blue: 222/255, alpha: 1),
        NSColor(srgbRed: 190/255, green: 197/255, blue: 206/255, alpha: 1),
        NSColor(srgbRed: 232/255, green: 236/255, blue: 242/255, alpha: 1)
    ])
    static let christmasAluminum = vertical([
        NSColor(srgbRed: 214/255, green: 78/255, blue: 82/255, alpha: 1),
        NSColor(srgbRed: 192/255, green: 58/255, blue: 62/255, alpha: 1),
        NSColor(srgbRed: 172/255, green: 46/255, blue: 50/255, alpha: 1),
        NSColor(srgbRed: 218/255, green: 86/255, blue: 90/255, alpha: 1)
    ])
    static let lcd = vertical([NSColor(HiFiColors.lcdGlassTop), NSColor(HiFiColors.lcdGlassBottom)])
    static let christmasLcd = vertical([NSColor(HiFiColors.christmasLcdGlassTop), NSColor(HiFiColors.christmasLcdGlassBottom)])

    private static func vertical(_ colors: [NSColor]) -> CGImage {
        let height = 1024
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: 1, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let gradient = CGGradient(colorsSpace: space, colors: colors.map(\.cgColor) as CFArray,
                                  locations: nil)!
        // Quartz uses a bottom-left origin; the top palette entry belongs at maxY.
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height), end: .zero, options: [])
        return context.makeImage()!
    }
}

/// Host the baked fill directly on a layer. A SwiftUI Image can still be flattened
/// into a CPU-rendered backing store alongside the surrounding controls.
struct SurfaceGradientView: NSViewRepresentable {
    let image: CGImage

    func makeNSView(context: Context) -> SurfaceGradientNSView {
        let view = SurfaceGradientNSView()
        view.setImage(image)
        return view
    }

    func updateNSView(_ view: SurfaceGradientNSView, context: Context) {
        view.setImage(image)
    }
}

final class SurfaceGradientNSView: NSView {
    private var image: CGImage?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.contentsGravity = .resize
        layer?.minificationFilter = .linear
        layer?.magnificationFilter = .linear
    }

    required init?(coder: NSCoder) { nil }

    func setImage(_ newImage: CGImage) {
        guard image !== newImage else { return }
        image = newImage
        layer?.contents = newImage
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Procedural Brushed Aluminum Surfaces

public struct BrushedAluminumSurface: View, Equatable {
    @Environment(\.christmasThemeEnabled) private var envChristmasTheme

    public var cornerRadius: CGFloat = 0
    public var isDarkAnodized: Bool = false
    public var shadowColor: Color = .clear
    public var shadowRadius: CGFloat = 0
    public var shadowY: CGFloat = 0
    public var isChristmasTheme: Bool? = nil

    public nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.cornerRadius == rhs.cornerRadius &&
        lhs.isDarkAnodized == rhs.isDarkAnodized &&
        lhs.shadowColor == rhs.shadowColor &&
        lhs.shadowRadius == rhs.shadowRadius &&
        lhs.shadowY == rhs.shadowY &&
        lhs.isChristmasTheme == rhs.isChristmasTheme
    }

    public init(
        cornerRadius: CGFloat = 0,
        isDarkAnodized: Bool = false,
        shadowColor: Color = .clear,
        shadowRadius: CGFloat = 0,
        shadowY: CGFloat = 0,
        isChristmasTheme: Bool? = nil
    ) {
        self.cornerRadius = cornerRadius
        self.isDarkAnodized = isDarkAnodized
        self.shadowColor = shadowColor
        self.shadowRadius = shadowRadius
        self.shadowY = shadowY
        self.isChristmasTheme = isChristmasTheme
    }

    public var body: some View {
        let christmasActive = isChristmasTheme ?? envChristmasTheme
        let baseColor: Color = {
            if isDarkAnodized {
                return Color(red: 34/255, green: 37/255, blue: 42/255)
            }
            return christmasActive
                ? Color(red: 192/255, green: 58/255, blue: 62/255)
                : Color(red: 208/255, green: 214/255, blue: 222/255)
        }()

        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(baseColor)
            .shadow(
                color: shadowRadius > 0 ? shadowColor : .clear,
                radius: shadowRadius,
                y: shadowY
            )
            .overlay {
                ZStack {
                    if isDarkAnodized {
                        // Correct the endpoints for aspect ratio so the satin finish stays at 12°.
                        GeometryReader { geometry in
                            let rise = tan(12 * Double.pi / 180) * geometry.size.width / max(1, geometry.size.height)
                            LinearGradient(
                                colors: [
                                    Color(red: 38/255, green: 41/255, blue: 46/255),
                                    Color(red: 31/255, green: 34/255, blue: 38/255),
                                    Color(red: 43/255, green: 46/255, blue: 51/255),
                                    Color(red: 26/255, green: 29/255, blue: 32/255)
                                ],
                                startPoint: UnitPoint(x: 0, y: 0.5 - rise / 2),
                                endPoint: UnitPoint(x: 1, y: 0.5 + rise / 2)
                            )
                        }
                        .overlay {
                            LinearGradient(colors: [.clear, .white.opacity(0.04), .clear],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                                .blendMode(.plusLighter)
                                .allowsHitTesting(false)
                        }
                    } else {
                        SurfaceGradientView(
                            image: christmasActive ? SurfaceGradientTexture.christmasAluminum : SurfaceGradientTexture.silver
                        )
                    }

                    (isDarkAnodized ? AluminumGrainTileTexture.darkImage : AluminumGrainTileTexture.lightImage)
                        .resizable(resizingMode: .tile)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(isDarkAnodized ? 0.15 : 0.45),
                                    Color.black.opacity(isDarkAnodized ? 0.60 : 0.25)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                        .drawingGroup()
                )
                .allowsHitTesting(false)
            }
    }
}

// MARK: - Tactile B&O Hardware Button Style

public struct BeoHardwareButtonStyle: ButtonStyle {
    public var isAccented: Bool
    public var accentColor: Color
    public var snowSeed: Int

    public init(isAccented: Bool = false, accentColor: Color = HiFiColors.amberGlowSoft, snowSeed: Int = 0) {
        self.isAccented = isAccented
        self.accentColor = accentColor
        self.snowSeed = snowSeed
    }

    public func makeBody(configuration: Configuration) -> some View {
        BeoHardwareButtonBody(
            configuration: configuration,
            isAccented: isAccented,
            accentColor: accentColor,
            snowSeed: snowSeed
        )
    }

    private struct BeoHardwareButtonBody: View {
        let configuration: Configuration
        let isAccented: Bool
        let accentColor: Color
        let snowSeed: Int

        @Environment(\.isEnabled) private var isEnabled: Bool
        @Environment(\.christmasThemeEnabled) private var isChristmasTheme: Bool
        @State private var isHovered: Bool = false

        private var isEffectivelyHovered: Bool {
            isHovered && isEnabled
        }

        // Backlit hover palette
        private static let buttonHoverCap = Color(red: 46 / 255.0, green: 50 / 255.0, blue: 55 / 255.0)     // #2E3237
        private static let buttonHoverLight = Color(red: 58 / 255.0, green: 63 / 255.0, blue: 69 / 255.0)   // #3A3F45
        private static let ledGreenHover = Color(red: 0.35, green: 0.95, blue: 0.45)                        // Hi-Fi backlit LED green

        var body: some View {
            let labelColor: Color = {
                if isEffectivelyHovered {
                    return Self.ledGreenHover
                } else if isAccented {
                    return accentColor
                } else {
                    return HiFiColors.buttonText
                }
            }()

            configuration.label
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .tracking(1.0)
                .foregroundStyle(labelColor)
                .shadow(
                    color: isEffectivelyHovered ? Color.green.opacity(0.4) : .clear,
                    radius: 4
                )
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
                .background(
                    ZStack {
                        // Base charcoal fill: shifts from #232528 to #2E3237 when hovered
                        RoundedRectangle(cornerRadius: 3.5)
                            .fill(
                                LinearGradient(
                                    colors: configuration.isPressed
                                        ? [HiFiColors.chassisDark, HiFiColors.buttonCharcoal]
                                        : (isEffectivelyHovered
                                            ? [Self.buttonHoverLight, Self.buttonHoverCap]
                                            : [HiFiColors.buttonFaceLight, HiFiColors.buttonCharcoal]),
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )

                        // Top bevel micro-highlight (brighter when hovered: 0.14 -> 0.28)
                        VStack {
                            RoundedRectangle(cornerRadius: 3.5)
                                .stroke(
                                    Color.white.opacity(configuration.isPressed ? 0.04 : (isEffectivelyHovered ? 0.28 : 0.14)),
                                    lineWidth: 0.75
                                )
                                .frame(height: 2)
                                .padding(.top, 0.5)
                                .padding(.horizontal, 1)
                            Spacer()
                        }

                        // Outer border bevel
                        RoundedRectangle(cornerRadius: 3.5)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(isEffectivelyHovered ? 0.22 : 0.12),
                                        Color.black.opacity(0.70)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1
                            )
                    }
                )
                .contentShape(RoundedRectangle(cornerRadius: 3.5))
                .onHover { isHovered = $0 }
                .overlay {
                    if isChristmasTheme {
                        FittedButtonSnowCapView(
                            shape: RoundedRectangle(cornerRadius: 3.5).inset(by: 0.75),
                            height: 4.5,
                            seed: snowSeed
                        )
                    }
                }
                // Bottom cast drop shadow for mechanical depth
                .shadow(
                    color: Color.black.opacity(configuration.isPressed ? 0.2 : (isEffectivelyHovered ? 0.65 : 0.55)),
                    radius: configuration.isPressed ? 1 : 2,
                    x: 0,
                    y: configuration.isPressed ? 0.5 : 2
                )
                .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
                .offset(y: configuration.isPressed ? 1.0 : 0.0)
                .animation(.easeOut(duration: 0.12), value: isHovered)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

// MARK: - Inner Shadow View Modifier

public struct InnerShadowModifier: ViewModifier {
    public var color: Color = Color.black.opacity(0.6)
    public var radius: CGFloat = 3
    public var offsetX: CGFloat = 0
    public var offsetY: CGFloat = 2

    public func body(content: Content) -> some View {
        content
            .overlay(
                GeometryReader { geo in
                    Rectangle()
                        .stroke(color, lineWidth: radius * 2)
                        .blur(radius: radius)
                        .offset(x: offsetX, y: offsetY)
                        .mask(Rectangle().fill(LinearGradient(colors: [.black], startPoint: .top, endPoint: .bottom)))
                }
            )
    }
}

public extension View {
    func innerShadow(
        color: Color = Color.black.opacity(0.65),
        radius: CGFloat = 3,
        offsetX: CGFloat = 0,
        offsetY: CGFloat = 2
    ) -> some View {
        modifier(InnerShadowModifier(color: color, radius: radius, offsetX: offsetX, offsetY: offsetY))
    }
}

// A clipped inner bezel and lower milled lip, shared by the three deck cutouts.
struct MilledCutoutModifier<S: Shape>: ViewModifier {
    let shape: S

    func body(content: Content) -> some View {
        content
            .clipShape(shape)
            .overlay {
                shape.stroke(Color.black.opacity(0.4), lineWidth: 8)
                    .blur(radius: 4)
                    .offset(y: 2)
                    .clipShape(shape)
                    .drawingGroup() // Rasterize only the static bevel, preserving its soft edge.
                    .allowsHitTesting(false)
            }
            .overlay {
                shape.stroke(
                    LinearGradient(colors: [.white.opacity(0.18), .clear, .black.opacity(0.6)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
            }
    }
}

extension View {
    func milledCutout<S: Shape>(_ shape: S) -> some View {
        modifier(MilledCutoutModifier(shape: shape))
    }

    /// Uniformly recessed LCD frame seat: all four edges sit evenly molded inside the housing
    /// with a dark outer bezel seam and symmetric inner shadow perimeter.
    func iTunesRecessedBevel<S: InsettableShape>(_ shape: S) -> some View {
        modifier(ITunesRecessedBevelModifier(shape: shape))
    }

    /// Smoothly dims a sage backlit LCD screen when no disc is loaded and brings
    /// the backlight back up when a disc appears, using an opaque tint overlay
    /// (avoiding blur/blend-mode behind-window readbacks).
    func lcdBacklightDimmed<S: Shape>(_ isDimmed: Bool, shape: S) -> some View {
        modifier(LCDBacklightDimmerModifier(isDimmed: isDimmed, shape: shape))
    }
}

// MARK: - LCD Backlight Dimming & Smooth Readout Transitions

struct LCDBacklightDimmerModifier<S: Shape>: ViewModifier {
    let isDimmed: Bool
    let shape: S

    func body(content: Content) -> some View {
        content
            .overlay {
                shape
                    .fill(Color(red: 0.08, green: 0.10, blue: 0.08))
                    .opacity(isDimmed ? 0.44 : 0.0)
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.65), value: isDimmed)
            }
    }
}

/// Crossfades LCD text changes (such as resolved bitrate or track metadata) in place
/// so newly discovered readouts fade in smoothly instead of popping in abruptly.
struct FadeLCDText: View {
    let text: String
    let font: Font
    let color: Color
    var alignment: Alignment = .leading
    var fadeInDuration: Double = 0.65
    var fadeOutDuration: Double = 0.18
    var lineLimit: Int? = 1

    var body: some View {
        ZStack(alignment: alignment) {
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(lineLimit)
                .truncationMode(.tail)
                .id(text)
                .transition(
                    .asymmetric(
                        insertion: .opacity.animation(.easeInOut(duration: fadeInDuration)),
                        removal: .opacity.animation(.easeOut(duration: fadeOutDuration))
                    )
                )
        }
        .animation(.easeInOut(duration: fadeInDuration), value: text)
    }
}

// MARK: - iTunes 5 Recessed LCD Bevel

struct ITunesRecessedBevelModifier<S: InsettableShape>: ViewModifier {
    let shape: S

    func body(content: Content) -> some View {
        content
            .clipShape(shape)
            .overlay {
                ZStack {
                    shape.inset(by: 1.0)
                        .strokeBorder(Color.black.opacity(0.14), lineWidth: 2.0)
                    shape
                        .strokeBorder(Color.black.opacity(0.45), lineWidth: 1.0)
                }
                .drawingGroup()
                .allowsHitTesting(false)
            }
    }
}

enum DigitalGlassTone {
    case aquaBlue
    case amberOrange
}

/// Rounded, silver-edged glass shared by the digital library controls.
struct DigitalGlassButtonStyle: ButtonStyle {
    var selected = false
    var diameter: CGFloat? = nil
    var height: CGFloat? = nil
    var horizontalPadding: CGFloat? = nil
    var fontSize: CGFloat = 12
    var segment: Int = 0 // -1: leading, 1: trailing
    var darkSocket = false
    var tone: DigitalGlassTone = .aquaBlue
    var backlightGlow: Color? = nil
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.christmasThemeEnabled) private var isChristmasTheme

    private func color(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 255) / 255,
              green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }

    private func gradientColors(pressed: Bool) -> [UInt32] {
        if selected {
            switch tone {
            case .aquaBlue:
                return pressed
                    ? [0x427bbd, 0x2465bb, 0x1650a5, 0x4298e5]
                    : [0x87bdf5, 0x428ce8, 0x1b6ad9, 0x59b8ff]
            case .amberOrange:
                return pressed
                    ? [0xd98020, 0xb85600, 0x8f3e00, 0xe08d30]
                    : [0xffe09a, 0xff9f2e, 0xe06900, 0xffbe55]
            }
        }
        return pressed
            ? [0xb5bbc4, 0xc8ced6, 0xb0b7c0, 0xd5dae0]
            : [0xffffff, 0xe6e9ed, 0xd2d6dc, 0xf2f4f7]
    }

    private func borderColors() -> [UInt32] {
        if darkSocket { return [0x0d1117, 0x0d1117, 0x0d1117] }
        if selected {
            switch tone {
            case .aquaBlue: return [0x123e7a, 0x123e7a, 0x0a2954]
            case .amberOrange: return [0x8a3d00, 0x702f00, 0x4f1f00]
            }
        }
        return [0x6e737a, 0x5a5e64, 0x43464b]
    }

    private var defaultActiveGlow: Color {
        switch tone {
        case .aquaBlue: return Color(red: 0.25, green: 0.65, blue: 1.0)
        case .amberOrange: return Color(red: 1.0, green: 0.52, blue: 0.06)
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: segment == 1 ? 0 : 999,
            bottomLeadingRadius: segment == 1 ? 0 : 999,
            bottomTrailingRadius: segment == -1 ? 0 : 999,
            topTrailingRadius: segment == -1 ? 0 : 999)
        let colors = gradientColors(pressed: configuration.isPressed)
        let locations: [CGFloat] = [0, 0.49, 0.51, 1]
        let border = borderColors()
        let activeGlow: Color? = {
            if let backlightGlow { return backlightGlow }
            if selected { return defaultActiveGlow }
            if configuration.isPressed { return Color.white }
            return nil
        }()
        let glowStrength: Double = {
            if backlightGlow != nil { return configuration.isPressed ? 1.0 : 0.90 }
            if selected { return configuration.isPressed ? 0.55 : 0.72 }
            if configuration.isPressed { return 0.90 }
            return 0.0
        }()
        let fgHex: UInt32 = {
            guard selected else { return 0x22252a }
            switch tone {
            case .aquaBlue: return 0x0d254c
            case .amberOrange: return 0x3b1800
            }
        }()
        let bottomBounce: Color = {
            if let activeGlow, glowStrength > 0 { return activeGlow.opacity(0.70) }
            if selected {
                return tone == .amberOrange ? Color.orange.opacity(0.75) : Color.cyan.opacity(0.6)
            }
            return .white.opacity(0.7)
        }()

        configuration.label
            .font(.system(size: fontSize, weight: selected ? .bold : .semibold))
            .foregroundStyle(color(fgHex))
            .shadow(color: .white.opacity(selected && tone == .amberOrange ? 0.45 : 0.65), radius: 0, y: 1)
            .padding(.horizontal, diameter == nil ? (horizontalPadding ?? 14) : 0)
            .frame(width: diameter, height: diameter ?? height ?? 24)
            .background {
                shape.fill(LinearGradient(stops: zip(colors, locations).map {
                    .init(color: color($0.0), location: $0.1)
                }, startPoint: .top, endPoint: .bottom))
                .overlay {
                    if (selected || (backlightGlow != nil && glowStrength > 0)) && !configuration.isPressed {
                        shape.fill(RadialGradient(
                            colors: [
                                (selected ? Color.white : (activeGlow ?? .white)).opacity(selected ? 0.95 : 0.38),
                                .clear
                            ],
                            center: UnitPoint(x: 0.5, y: -0.1),
                            startRadius: 0,
                            endRadius: diameter ?? 38
                        ))
                    }
                }
                .overlay {
                    shape.inset(by: 1).strokeBorder(LinearGradient(
                        colors: [
                            configuration.isPressed ? .black.opacity(0.35) : .white.opacity(0.95),
                            .clear,
                            bottomBounce
                        ],
                        startPoint: .top, endPoint: .bottom), lineWidth: 1)
                }
                .overlay {
                    shape.strokeBorder(LinearGradient(colors: border.map { color(UInt32($0)) },
                        startPoint: .top, endPoint: .bottom), lineWidth: 1)
                }
                .overlay {
                    if isChristmasTheme {
                        FittedButtonSnowCapView(
                            shape: shape.inset(by: 0.9),
                            height: diameter != nil ? max(4.0, (diameter ?? 24) * 0.16) : 5.2,
                            seed: segment + 4
                        )
                    }
                }
                .shadow(color: .white.opacity(darkSocket ? 0.12 : 0.75), radius: 0, y: 1)
                .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                .shadow(
                    color: (isEnabled && glowStrength > 0)
                        ? (activeGlow ?? .clear).opacity(0.85 * glowStrength)
                        : .clear,
                    radius: 7
                )
            }
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.4)
    }
}

struct DigitalGlassVolume: View {
    var volume: Float
    var muted: Bool
    var scale: CGFloat = 1.0
    var onVolumeChange: (Float) -> Void

    private let barCount = 10

    var body: some View {
        Canvas { context, size in
            let spacing = 4.0 * scale
            let totalSpacing = spacing * CGFloat(barCount - 1)
            let barWidth = max(1.0, (size.width - totalSpacing) / CGFloat(barCount))
            let barHeight = max(1.0, size.height - 6.0 * scale)
            let y = 3.0 * scale
            let corner = 1.5 * scale

            let litGradient = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [Color.white, Color(white: 0.90)]),
                startPoint: CGPoint(x: 0, y: y),
                endPoint: CGPoint(x: 0, y: y + barHeight)
            )
            let unlitGradient = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [Color.black.opacity(0.30), Color.black.opacity(0.20)]),
                startPoint: CGPoint(x: 0, y: y),
                endPoint: CGPoint(x: 0, y: y + barHeight)
            )

            var litCombinedPath = Path()
            for index in 0..<barCount {
                let threshold = Float(index) / Float(barCount)
                let isLit = !muted && volume > threshold + 0.01
                let x = CGFloat(index) * (barWidth + spacing)
                let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
                let path = Path(roundedRect: rect, cornerRadius: corner)

                if isLit {
                    litCombinedPath.addPath(path)
                } else {
                    let bounceRect = rect.offsetBy(dx: 0, dy: 0.5)
                    context.fill(Path(roundedRect: bounceRect, cornerRadius: corner), with: .color(Color.white.opacity(0.32)))
                    context.fill(path, with: unlitGradient)
                    context.stroke(path, with: .color(Color.black.opacity(0.22)), lineWidth: 0.75)
                }
            }

            if !litCombinedPath.isEmpty {
                context.drawLayer { layerCtx in
                    layerCtx.addFilter(.shadow(color: Color.white.opacity(0.65), radius: 2.5 * scale, x: 0, y: 0))
                    layerCtx.fill(litCombinedPath, with: litGradient)
                }
                context.stroke(litCombinedPath, with: .color(Color.white.opacity(0.95)), lineWidth: 0.75)
            }
        }
        .frame(width: 116 * scale, height: 26 * scale)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let width = max(1.0, 116.0 * scale)
                    let next = Float(max(0, min(1, value.location.x / width)))
                    onVolumeChange(next)
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Volume")
        .accessibilityValue("\(Int(volume * 100)) percent")
        .accessibilityAdjustableAction { direction in
            onVolumeChange(max(0, min(1, volume + (direction == .increment ? 0.1 : -0.1))))
        }
    }
}
