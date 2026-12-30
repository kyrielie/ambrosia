// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import SwiftUI

/// Native SwiftUI OKLCH Surface & Accent Wheel with switchable Mood Pin sets,
/// draggable polar puck, Tint Strength slider, Accent Harmony selector,
/// 5-token live swatch strip, and Reset to Default button.
struct OKLCHColorWheelView: View {
    let isDark: Bool

    @Bindable private var themeStore = ThemePaletteStore.shared

    private let wheelDiameter: CGFloat = 176

    private var activePins: [MoodPin] {
        OKLCHColorEngine.pins(for: themeStore.moodPinSet)
    }

    private var derivedSurface: OKLCHDerivedSurface {
        themeStore.resolvedDerivedSurface(isDark: isDark)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                wheelCanvas
                    .frame(width: wheelDiameter, height: wheelDiameter)

                VStack(alignment: .leading, spacing: 10) {
                    Picker("Mood Pins", selection: $themeStore.moodPinSet) {
                        ForEach(MoodPinSet.allCases) { set in
                            Text(set.displayName).tag(set)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)

                    moodPinChipGrid

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Tint Strength")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(themeStore.tintStrength <= 1.0 ? "Default" : "\(Int(round(themeStore.tintStrength)))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { themeStore.tintStrength },
                                set: { themeStore.tintStrength = round($0) }
                            ),
                            in: 0...100
                        )
                    }

                    Picker("Accent Harmony", selection: $themeStore.accentHarmony) {
                        ForEach(AccentHarmony.allCases) { harmony in
                            Text(harmony.displayName).tag(harmony)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)

                    HStack {
                        Spacer()
                        Button("Reset to Default") {
                            themeStore.resetSurfaceToDefault()
                        }
                        .controlSize(.small)
                        .disabled(!themeStore.hasCustomSurface && themeStore.accentHarmony == .matched)
                    }
                }
            }

            tokenSwatchStrip
        }
        .padding(.vertical, 4)
    }

    // MARK: - Interactive OKLCH Wheel

    private var wheelCanvas: some View {
        let radius = wheelDiameter / 2.0
        let puckOffset = OKLCHColorEngine.wheelToPolar(
            hue: themeStore.seedHue,
            tintStrength: themeStore.tintStrength,
            radius: Double(radius - 10)
        )

        return ZStack {
            OKLCHColorWheelBackdrop(isDark: isDark)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let dx = Double(value.location.x - radius)
                            let dy = Double(value.location.y - radius)
                            let result = OKLCHColorEngine.polarToWheel(
                                dx: dx,
                                dy: dy,
                                radius: Double(radius - 10)
                            )
                            themeStore.setSeed(hue: result.hue, tintStrength: result.tintStrength, persist: false)
                        }
                        .onEnded { value in
                            let dx = Double(value.location.x - radius)
                            let dy = Double(value.location.y - radius)
                            let result = OKLCHColorEngine.polarToWheel(
                                dx: dx,
                                dy: dy,
                                radius: Double(radius - 10)
                            )
                            themeStore.setSeed(hue: result.hue, tintStrength: result.tintStrength, persist: true)
                        }
                )

            ForEach(activePins) { pin in
                let offset = OKLCHColorEngine.wheelToPolar(
                    hue: pin.hue,
                    tintStrength: pin.tint,
                    radius: Double(radius - 10)
                )
                Button {
                    applyPin(pin)
                } label: {
                    Circle()
                        .fill(Color(hex: pin.dotHex) ?? .accentColor)
                        .frame(width: 10, height: 10)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5)
                        )
                        .shadow(color: .black.opacity(0.28), radius: 1.5, y: 0.5)
                }
                .buttonStyle(.plain)
                .help(pin.label)
                .accessibilityLabel(pin.label)
                .offset(x: CGFloat(offset.dx), y: CGFloat(offset.dy))
            }

            Circle()
                .fill(Color(hex: derivedSurface.accent) ?? .accentColor)
                .frame(width: 16, height: 16)
                .overlay(
                    Circle()
                        .strokeBorder(Color.white, lineWidth: 2.5)
                )
                .shadow(color: .black.opacity(0.35), radius: 2.5, y: 1)
                .offset(x: CGFloat(puckOffset.dx), y: CGFloat(puckOffset.dy))
                .allowsHitTesting(false)
        }
    }

    // MARK: - Mood Pin Chips

    private var moodPinChipGrid: some View {
        FlowLayout(spacing: 5) {
            ForEach(activePins) { pin in
                let isActive = isPinActive(pin)
                Button {
                    applyPin(pin)
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Color(hex: pin.dotHex) ?? .accentColor)
                            .frame(width: 7, height: 7)
                        Text(pin.label)
                            .font(.caption2)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(isActive ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(isActive ? Color.accentColor : Color.clear, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 5-Token Swatch Strip

    private var tokenSwatchStrip: some View {
        let tokens: [(String, String)] = [
            ("List", derivedSurface.list),
            ("Card", derivedSurface.card),
            ("Text", derivedSurface.text),
            ("Meta", derivedSurface.secondaryText),
            ("Accent", derivedSurface.accent)
        ]

        return HStack(spacing: 8) {
            ForEach(tokens, id: \.0) { label, hex in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color(hex: hex) ?? .gray)
                        .frame(width: 18, height: 14)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.75)
                        )
                    Text(label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .help("\(label): \(hex)")
            }
            Spacer()
        }
    }

    // MARK: - Helpers

    private func applyPin(_ pin: MoodPin) {
        themeStore.seedHue = pin.hue
        themeStore.tintStrength = pin.tint
        themeStore.accentHarmony = pin.harmony
    }

    private func isPinActive(_ pin: MoodPin) -> Bool {
        guard themeStore.hasCustomSurface else { return false }
        let hueDelta = abs(OKLCHColorEngine.normalizeHue(themeStore.seedHue - pin.hue))
        let shortestHueDelta = min(hueDelta, 360.0 - hueDelta)
        return shortestHueDelta < 2.0
            && abs(themeStore.tintStrength - pin.tint) < 2.0
            && themeStore.accentHarmony == pin.harmony
    }
}

private struct OKLCHColorWheelBackdrop: View, Equatable {
    let isDark: Bool

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let maxR = min(size.width, size.height) / 2 - 4
            let rings = 10
            let slices = 72
            let sliceAngle = (2.0 * Double.pi) / Double(slices)
            let baseL = isDark ? 0.58 : 0.74

            for ring in 0..<rings {
                let innerR = maxR * CGFloat(ring) / CGFloat(rings)
                let outerR = maxR * CGFloat(ring + 1) / CGFloat(rings)
                let frac = (Double(ring) + 0.5) / Double(rings)
                let chroma = 0.01 + 0.145 * frac

                for slice in 0..<slices {
                    let startRad = Double(slice) * sliceAngle
                    let endRad = startRad + sliceAngle + 0.012
                    let hueDeg = (Double(slice) + 0.5) * (360.0 / Double(slices))
                    let hex = OKLCHColorEngine.oklchToHex(
                        lightness: baseL,
                        chroma: chroma,
                        hueDegrees: hueDeg
                    )
                    var path = Path()
                    path.addArc(
                        center: center,
                        radius: outerR,
                        startAngle: .radians(startRad),
                        endAngle: .radians(endRad),
                        clockwise: false
                    )
                    path.addArc(
                        center: center,
                        radius: innerR,
                        startAngle: .radians(endRad),
                        endAngle: .radians(startRad),
                        clockwise: true
                    )
                    path.closeSubpath()
                    context.fill(path, with: .color(Color(hex: hex) ?? .gray))
                }
            }

            let neutralCircle = Path(ellipseIn: CGRect(
                x: center.x - 14,
                y: center.y - 14,
                width: 28,
                height: 28
            ))
            context.fill(
                neutralCircle,
                with: .color(isDark ? Color(white: 0.20) : Color(white: 0.96))
            )
        }
        .drawingGroup()
        .clipShape(Circle())
        .overlay(
            Circle()
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
    }
}
