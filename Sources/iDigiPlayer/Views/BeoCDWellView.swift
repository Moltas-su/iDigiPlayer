import SwiftUI
import AppKit

public struct BeoCDWellView: View, Equatable {
    /// Layout size of the mechanism: exactly the visible recessed bay.
    /// Nothing (including bridge shadows) draws outside these bounds.
    nonisolated public static let canvasSize = CGSize(width: 286, height: 300)

    /// Diameter of the circular well socket cavity ("the black sprite").
    nonisolated public static let wellDiameter: CGFloat = 230

    /// Diameter of the optical CD, dimensioned to fit cleanly inside the 230pt socket cavity.
    nonisolated public static let discDiameter: CGFloat = 226

    /// True Red Book CD center hole diameter (15mm / 120mm = 12.5% of 226pt ≈ 28pt).
    nonisolated public static let spindleHoleDiameter: CGFloat = 28

    /// Legacy constant retained for any external references.
    nonisolated public static let puckDiameter: CGFloat = 28

    public let discTitle: String
    public let isDiscPresent: Bool
    /// True only when `playbackState == .playing`. Background RAM caching
    /// never spins the visual disc.
    public let isPlaying: Bool
    public let illumination: Double
    public let discArtwork: NSImage?
    public let isChristmasTheme: Bool

    nonisolated public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.discTitle == rhs.discTitle &&
        lhs.isDiscPresent == rhs.isDiscPresent &&
        lhs.isPlaying == rhs.isPlaying &&
        abs(lhs.illumination - rhs.illumination) < 0.001 &&
        lhs.discArtwork === rhs.discArtwork &&
        lhs.isChristmasTheme == rhs.isChristmasTheme
    }

    // Physical simulation anchor state (only mutated on play/pause transitions, never per frame)
    @State private var phaseStartDate: Date = .now
    @State private var phaseStartSpeed: Double = 0.0
    @State private var phaseStartAngle: Double = 0.0
    @State private var isCoastedToStop: Bool = true

    // Simulation constants adapted from CDPlayer-2.21.0 disc.js
    private let spinUpTau: Double = 0.380               // 380ms acceleration time constant
    private let windDownTau: Double = 0.700             // 700ms deceleration time constant
    private let cutoffThreshold: Double = 0.002         // Normalized halt speed cutoff
    private let nominalDegreesPerSecond: Double = 180.0 // ~30 RPM visual CD rotation speed

    public init(
        discTitle: String,
        isDiscPresent: Bool,
        isPlaying: Bool,
        illumination: Double? = nil,
        discArtwork: NSImage? = nil,
        isChristmasTheme: Bool = false
    ) {
        self.discTitle = discTitle
        self.isDiscPresent = isDiscPresent
        self.isPlaying = isPlaying
        self.illumination = illumination ?? (isDiscPresent ? 1 : 0.3)
        self.discArtwork = discArtwork
        self.isChristmasTheme = isChristmasTheme
    }

    private var isTargetSpinning: Bool {
        isDiscPresent && isPlaying
    }

    /// Computes analytical exponential spin-up/wind-down kinematics at `date` without mutating `@State` per frame.
    private func kinematics(at date: Date, targetSpinning: Bool) -> (speed: Double, angle: Double, hasStopped: Bool) {
        if !targetSpinning && isCoastedToStop {
            return (0.0, phaseStartAngle, true)
        }
        let dt = max(0.0, date.timeIntervalSince(phaseStartDate))
        let targetSpeed: Double = targetSpinning ? 1.0 : 0.0
        let tau = targetSpinning ? spinUpTau : windDownTau

        if targetSpinning {
            let speed = min(1.0, max(0.0, targetSpeed + (phaseStartSpeed - targetSpeed) * exp(-dt / tau)))
            let integratedSpeed = targetSpeed * dt + (phaseStartSpeed - targetSpeed) * tau * (1.0 - exp(-dt / tau))
            let angle = (phaseStartAngle + nominalDegreesPerSecond * integratedSpeed).truncatingRemainder(dividingBy: 36000.0)
            return (speed, angle, false)
        } else {
            guard phaseStartSpeed > cutoffThreshold else {
                return (0.0, phaseStartAngle, true)
            }
            let stopTime = tau * log(phaseStartSpeed / cutoffThreshold)
            let clampedDt = min(dt, max(0.0, stopTime))
            let rawSpeed = phaseStartSpeed * exp(-dt / tau)
            let hasStopped = (dt >= stopTime || rawSpeed < cutoffThreshold)
            let speed = hasStopped ? 0.0 : min(1.0, max(0.0, rawSpeed))
            let integratedSpeed = phaseStartSpeed * tau * (1.0 - exp(-clampedDt / tau))
            let angle = (phaseStartAngle + nominalDegreesPerSecond * integratedSpeed).truncatingRemainder(dividingBy: 36000.0)
            return (speed, angle, hasStopped)
        }
    }

    public var body: some View {
        ZStack {
            // 1. Vertical recessed bay and illuminated side walls (native vector resolution for 4K)
            recessedBay

            // 2. Complete circular machined well and dark center motor spindle
            circularWell

            // 3. Only the optical disc rotates, underneath the upper/lower bridges.
            if isDiscPresent {
                Circle()
                    .fill(Color.black)
                    .frame(width: Self.discDiameter, height: Self.discDiameter)
                    .shadow(color: .black.opacity(0.45), radius: 3, y: 2)

                TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isTargetSpinning && isCoastedToStop)) { context in
                    let state = kinematics(at: context.date, targetSpinning: isTargetSpinning)

                    SpinningDiscArtworkView(discTitle: discTitle, discArtwork: discArtwork)
                        .equatable()
                        .rotationEffect(.degrees(state.angle))
                        .onChange(of: state.hasStopped) { _, stopped in
                            if stopped && !isTargetSpinning && !isCoastedToStop {
                                phaseStartAngle = state.angle
                                phaseStartSpeed = 0.0
                                isCoastedToStop = true
                            }
                        }
                }
                .onAppear {
                    if isTargetSpinning && isCoastedToStop {
                        phaseStartDate = Date()
                        phaseStartSpeed = 0.0
                        isCoastedToStop = false
                    }
                }
                .onChange(of: isTargetSpinning) { _, spinning in
                    let now = Date()
                    let current = kinematics(at: now, targetSpinning: !spinning)
                    phaseStartSpeed = current.speed
                    phaseStartAngle = current.angle
                    phaseStartDate = now
                    isCoastedToStop = !spinning && current.speed <= cutoffThreshold
                    if isCoastedToStop { phaseStartSpeed = 0.0 }
                }

                // Subtle recessed dark-anodized motor spindle pin inside the 28pt center hole
                centerSpindleHubView
                    .allowsHitTesting(false)
            }

            // 4. Raised bridges physically obscure the disc's top/bottom edges (native vector resolution).
            bridgePlates
                .allowsHitTesting(false)
        }
        .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
        // Keep bridge drop shadows inside the bay so its outer edges are exact.
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .onChange(of: isDiscPresent) { _, present in
            if !present {
                phaseStartSpeed = 0.0
                phaseStartAngle = 0.0
                isCoastedToStop = true
            }
        }
    }

    private func metal(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 255) / 255,
              green: Double((hex >> 8) & 255) / 255,
              blue: Double(hex & 255) / 255)
    }

    // MARK: - Layer 1: Recessed Bay and Side-Wall Lighting

    private var recessedBay: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10)
                .fill(metal(0x141619))

            HStack(spacing: 0) {
                sideWallLight(isLeft: true)
                Spacer(minLength: 0)
                sideWallLight(isLeft: false)
            }
            .padding(.horizontal, 2)
        }
        .frame(width: 286, height: 300)
        .milledCutout(RoundedRectangle(cornerRadius: 10))
    }

    private func sideWallLight(isLeft: Bool) -> some View {
        let glowColor = isChristmasTheme
            ? Color(red: 0.20, green: 0.94, blue: 0.42)
            : Color(red: 1, green: 0.72, blue: 0.28)
        let barColors: [Color] = isChristmasTheme
            ? [metal(0xB8FFCA), metal(0x2EE664), metal(0xB8FFCA)]
            : [metal(0xFFE099), metal(0xFFB347), metal(0xFFE099)]

        return ZStack(alignment: isLeft ? .leading : .trailing) {
            LinearGradient(
                colors: [glowColor.opacity(0.35), .clear],
                startPoint: isLeft ? .leading : .trailing,
                endPoint: isLeft ? .trailing : .leading
            )
            .frame(width: 36)

            Rectangle()
                .fill(LinearGradient(
                    colors: barColors,
                    startPoint: .top, endPoint: .bottom
                ))
                .frame(width: 14)
        }
        .frame(width: 50, height: 150, alignment: isLeft ? .leading : .trailing)
        .opacity(illumination)
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.35), value: illumination)
    }

    // MARK: - Layer 2: Full Circular Machined Well

    private var circularWell: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(
                    colors: [metal(0x1C1F24), metal(0x0E1013)],
                    center: .center, startRadius: 0, endRadius: Self.wellDiameter / 2
                ))
                .overlay {
                    if !isDiscPresent {
                        Circle().stroke(Color.white.opacity(0.05), lineWidth: 0.5)
                            .padding(20)
                        Circle().stroke(Color.white.opacity(0.05), lineWidth: 0.5)
                            .padding(40)
                        centerSpindleHubView
                    }
                }
                .overlay {
                    Circle().strokeBorder(LinearGradient(
                        colors: [metal(0x5A626C), metal(0x252A30)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ), lineWidth: 1.5)
                }
                .frame(width: Self.wellDiameter, height: Self.wellDiameter)
        }
    }

    /// Radially symmetrical dark-anodized spindle motor hub seated inside the 28pt CD center hole.
    private var centerSpindleHubView: some View {
        ZStack {
            // Outer 28pt dark recessed well cavity with a uniform 360° rim
            Circle()
                .fill(
                    RadialGradient(
                        colors: [metal(0x16191E), metal(0x0A0C0E)],
                        center: .center,
                        startRadius: 0,
                        endRadius: Self.spindleHoleDiameter / 2
                    )
                )
                .overlay {
                    Circle()
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                }
                .frame(width: Self.spindleHoleDiameter, height: Self.spindleHoleDiameter)

            // Middle 18pt concentric machined clamping ring (centered at .center)
            Circle()
                .fill(
                    RadialGradient(
                        colors: [metal(0x2F353E), metal(0x1B1F26)],
                        center: .center,
                        startRadius: 2,
                        endRadius: 9
                    )
                )
                .overlay {
                    Circle()
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.8)
                }
                .frame(width: 18, height: 18)

            // Innermost 6pt center motor spindle pin (centered at .center)
            Circle()
                .fill(
                    RadialGradient(
                        colors: [metal(0x5A6270), metal(0x2B3038)],
                        center: .center,
                        startRadius: 0,
                        endRadius: 3
                    )
                )
                .overlay {
                    Circle()
                        .strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5)
                }
                .frame(width: 6, height: 6)
        }
        .frame(width: Self.spindleHoleDiameter, height: Self.spindleHoleDiameter)
    }

    // MARK: - Layer 4: Raised Aluminum Bridges and Circular Trim

    private var bridgePlates: some View {
        ZStack {
            VStack(spacing: 164) {
                bridgePlate
                    .overlay(alignment: .top) {
                        let downlight = isChristmasTheme ? HiFiColors.christmasLcdDownlight : HiFiColors.lcdDownlight
                        LinearGradient(colors: [downlight.opacity(0.18), .clear],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 10)
                            .allowsHitTesting(false)
                    }
                bridgePlate
            }
            .shadow(color: .black.opacity(0.45), radius: 6, y: 3)

            // The silver arc is engraved across the plates at the well's
            // circumference; masking keeps the middle window unobstructed.
            Circle()
                .strokeBorder(LinearGradient(
                    colors: [metal(0xC8D0D8), metal(0x7A828C)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ), lineWidth: 2.5)
                .frame(width: Self.wellDiameter + 4, height: Self.wellDiameter + 4)
                .frame(width: Self.canvasSize.width, height: 300)
                .mask {
                    VStack(spacing: 164) {
                        Rectangle().frame(height: 68)
                        Rectangle().frame(height: 68)
                    }
                }
        }
        .frame(width: Self.canvasSize.width, height: 300)
    }

    private var bridgePlate: some View {
        let plateColors: [Color] = isChristmasTheme
            ? [metal(0xD8565A), metal(0xC03A3E), metal(0xA62C30)]
            : [metal(0xEBF0F5), metal(0xD3DAE2), metal(0xBCC4CE)]
        return Rectangle()
            .fill(LinearGradient(
                colors: plateColors,
                startPoint: .top, endPoint: .bottom
            ))
            .overlay {
                AluminumGrainTileTexture.bridgeImage
                    .resizable(resizingMode: .tile)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .top) {
                Rectangle().fill(Color.white.opacity(0.75)).frame(height: 1)
            }
            .frame(width: Self.canvasSize.width, height: 68)
    }
}

/// Donut shape that masks the outer CD circle while punching out the exact 28pt center spindle hole.
private struct CDDonutMaskShape: Shape {
    let holeDiameter: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addEllipse(in: rect)
        let holeRect = CGRect(
            x: rect.midX - holeDiameter / 2,
            y: rect.midY - holeDiameter / 2,
            width: holeDiameter,
            height: holeDiameter
        )
        path.addEllipse(in: holeRect)
        return path
    }
}

private struct SpinningDiscArtworkView: View, Equatable {
    let discTitle: String
    let discArtwork: NSImage?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.discTitle == rhs.discTitle && lhs.discArtwork === rhs.discArtwork
    }

    private func metal(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 255) / 255,
              green: Double((hex >> 8) & 255) / 255,
              blue: Double(hex & 255) / 255)
    }

    // MARK: - Layer 3: Silver Optical Disc or Printed CD Artwork (with 28pt Center Hole)

    var body: some View {
        if let discArtwork {
            // Keep source artwork at full resolution when the enclosing deck scales up.
            // A drawing group here rasterizes at the small reference-disc size first.
            discBody(artwork: discArtwork)
        } else {
            discBody(artwork: nil)
                .drawingGroup()
        }
    }

    private func discBody(artwork: NSImage?) -> some View {
        ZStack {
            // Outer polycarbonate rim
            Circle()
                .fill(AngularGradient(
                    colors: [metal(0xD8DEE6), metal(0x9BA3AE), metal(0xF2F5F8),
                             metal(0x8C95A0), metal(0xD8DEE6)],
                    center: .center
                ))

            if let artwork = artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
                    .scaledToFill()
                    .frame(width: BeoCDWellView.discDiameter - 4, height: BeoCDWellView.discDiameter - 4)
                    .clipShape(Circle())
            } else {
                Circle().inset(by: 3)
                    .fill(AngularGradient(
                        colors: [.cyan, .purple, .pink, .yellow, .green, .blue, .cyan],
                        center: .center
                    ))
                    .opacity(0.18)

                ForEach([124, 158, 192], id: \.self) { diameter in
                    Circle().stroke(Color.white.opacity(0.14), lineWidth: 0.5)
                        .frame(width: CGFloat(diameter), height: CGFloat(diameter))
                }

                // Clear inner polycarbonate clamping ring on procedural disc
                Circle()
                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 1.0)
                    .frame(width: 58, height: 58)

                // Printed lettering follows the track circle and rotates with it.
                circularLabel

                Text(discTitle.uppercased())
                    .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(metal(0x343A42))
                    .lineLimit(1)
                    .frame(width: 135)
                    .offset(y: 58)
            }

            // Outer polycarbonate edge bevels
            Circle().strokeBorder(Color.white.opacity(0.38), lineWidth: 2.0)
            Circle().inset(by: 2.0).strokeBorder(Color.black.opacity(0.22), lineWidth: 0.6)

            // Crisp machined inner rim around the 28pt punched spindle hole
            Circle()
                .strokeBorder(Color.white.opacity(0.45), lineWidth: 1.0)
                .frame(width: BeoCDWellView.spindleHoleDiameter + 1.5,
                       height: BeoCDWellView.spindleHoleDiameter + 1.5)
        }
        .frame(width: BeoCDWellView.discDiameter, height: BeoCDWellView.discDiameter)
        .clipShape(
            CDDonutMaskShape(holeDiameter: BeoCDWellView.spindleHoleDiameter),
            style: FillStyle(eoFill: true)
        )
    }

    private static let circularLabelCharacters = Array("COMPACT DISC • DIGITAL AUDIO • 16 BIT / 44.1 kHz • ")

    private var circularLabel: some View {
        let characters = Self.circularLabelCharacters
        return ZStack {
            ForEach(characters.indices, id: \.self) { index in
                Text(String(characters[index]))
                    .font(.system(size: 5.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(metal(0x343A42))
                    .offset(y: -87.5)
                    .rotationEffect(.degrees(Double(index) / Double(characters.count) * 360))
            }
        }
    }
}
