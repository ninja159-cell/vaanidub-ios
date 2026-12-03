import ImageIO
import QuartzCore
import SwiftUI

// The owner's concept look: navy background, frosted-glass cards with a thin blue-grey rim,
// an electric-blue glowing primary action, and a 3D glass prism hero that turns words in other
// scripts into Hindi. Everything here is plain SwiftUI (Canvas + TimelineView), no 3D engine.

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

// MARK: - Glass

struct VDGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    var fill: Double = 0.07
    var highlight = true

    func body(content: Content) -> some View {
        content
            .background(
                shape.fill(LinearGradient(colors: [Color.white.opacity(fill + 0.035), Color.white.opacity(fill * 0.55)],
                                          startPoint: .top, endPoint: .bottom))
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(colors: [Color.white.opacity(highlight ? 0.30 : 0.16), Theme.rim, Color.white.opacity(0.05)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 1)
            )
    }
}

extension View {
    func vdGlass(_ radius: CGFloat = 24, fill: Double = 0.07) -> some View {
        modifier(VDGlass(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), fill: fill))
    }
    func vdGlassCapsule(fill: Double = 0.07) -> some View {
        modifier(VDGlass(shape: Capsule(), fill: fill))
    }
    func vdGlassCircle(fill: Double = 0.08) -> some View {
        modifier(VDGlass(shape: Circle(), fill: fill))
    }

    /// A tab's content under the floating glass bar: system bar hidden, room left at the bottom.
    func conceptTabContent(hidden: Bool) -> some View {
        self.toolbar(.hidden, for: .tabBar)
            .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: hidden ? 0 : 72) }
    }

    /// Staggered entrance: fades in and rises a little, once, when `shown` turns true.
    func vdRise(_ index: Int, shown: Bool) -> some View {
        self.opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 18)
            .scaleEffect(shown ? 1 : 0.985, anchor: .top)
            .animation(.spring(response: 0.55, dampingFraction: 0.86).delay(0.06 * Double(index)), value: shown)
    }
}

/// Full-screen navy gradient with a soft blue bloom near the top, like the concept.
struct ConceptBackground: View {
    var body: some View {
        ZStack {
            Theme.background
            RadialGradient(colors: [Color(hex: 0x2F6BFF, alpha: 0.22), .clear],
                           center: UnitPoint(x: 0.5, y: 0.12), startRadius: 0, endRadius: 360)
            RadialGradient(colors: [Color(hex: 0x3FD3FF, alpha: 0.06), .clear],
                           center: UnitPoint(x: 0.95, y: 0.55), startRadius: 0, endRadius: 300)
        }
        .ignoresSafeArea()
    }
}

/// Springy press feedback for glass buttons.
struct PressScaleStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .brightness(configuration.isPressed ? 0.05 : 0)
            .animation(.spring(response: 0.28, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: - Small pieces

/// The waveform logo: five bars that breathe slowly.
struct WaveLogo: View {
    var height: CGFloat = 22
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: reduceMotion)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(0..<5, id: \.self) { i in
                    let base: [CGFloat] = [0.35, 0.7, 1.0, 0.7, 0.35]
                    let k: CGFloat = reduceMotion ? 1 : CGFloat(0.8 + 0.2 * sin(t * 3 + Double(i) * 0.9))
                    Capsule()
                        .fill(LinearGradient(colors: [Theme.cyan, Theme.accent], startPoint: .top, endPoint: .bottom))
                        .frame(width: 3.2, height: height * base[i] * k)
                }
            }
            .frame(height: height)
        }
    }
}

/// Animated equaliser bars used on the selected language chip and the selected voice card.
struct MiniWaveform: View {
    var color: Color = .white
    var bars = 4
    var height: CGFloat = 14
    var active = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !active || reduceMotion)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<bars, id: \.self) { i in
                    let still: [CGFloat] = [0.5, 0.9, 0.65, 0.8, 0.45]
                    let v: CGFloat = active && !reduceMotion
                        ? CGFloat(0.35 + 0.65 * abs(sin(t * (3.1 + Double(i) * 0.7) + Double(i))))
                        : still[i % 5]
                    Capsule().fill(color).frame(width: 2.4, height: max(3, height * v))
                }
            }
            .frame(height: height)
        }
    }
}

/// "● ऑन-डिवाइस AI" status pill with a softly pulsing green dot.
struct OnDevicePill: View {
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 7) {
            ZStack {
                Circle().fill(Theme.green.opacity(0.35)).frame(width: 14, height: 14)
                    .scaleEffect(pulse ? 1.25 : 0.7).opacity(pulse ? 0 : 1)
                Circle().fill(Theme.green).frame(width: 8, height: 8)
                    .shadow(color: Theme.green.opacity(0.8), radius: 4)
            }
            Text("फ़ोन में ही अनुवाद")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 11)
        .frame(height: 36)
        .vdGlassCapsule()
        .onAppear {
            withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { pulse = true }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Glass pill used for "हिंग्लिश" and "1.0x स्पीड".
struct GlassPill: View {
    let icon: String
    let title: String
    var on: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold))
                Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    .contentTransition(.numericText())
            }
            .foregroundStyle(on ? Theme.text : Theme.textSecondary)
            .frame(maxWidth: .infinity, minHeight: 46)
            .vdGlassCapsule(fill: on ? 0.09 : 0.05)
            .overlay(Capsule().strokeBorder(Theme.accent.opacity(on ? 0.75 : 0), lineWidth: 1.2))
            .shadow(color: Theme.accent.opacity(on ? 0.25 : 0), radius: 10)
        }
        .buttonStyle(PressScaleStyle())
    }
}

/// The big blue "देखें और डब करें" label: gradient capsule, glow, and a slow light sweep.
struct PrimaryGlowLabel: View {
    let icon: String
    let title: String
    @State private var sweep = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: icon).font(.system(size: 15, weight: .bold))
            Text(title).font(.system(size: 17, weight: .bold)).lineLimit(1).minimumScaleFactor(0.85)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(Capsule().fill(Theme.primaryGradient))
        .overlay(
            GeometryReader { g in
                LinearGradient(colors: [.clear, .white.opacity(0.28), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: g.size.width * 0.35)
                    .rotationEffect(.degrees(18))
                    .offset(x: sweep ? g.size.width * 1.2 : -g.size.width * 0.5)
            }
            .clipShape(Capsule())
            .allowsHitTesting(false)
        )
        .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
        .shadow(color: Theme.accent.opacity(0.55), radius: 18, y: 6)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.6).delay(0.8).repeatForever(autoreverses: false)) { sweep = true }
        }
    }
}

// MARK: - Floating glass tab bar

struct ConceptTabBar: View {
    @Binding var selected: AppTab
    @Namespace private var ns

    private struct Item: Identifiable {
        let tab: AppTab
        let title: String
        let icon: String
        var id: String { title }
    }
    private let items: [Item] = [
        Item(tab: .home, title: "होम", icon: "house.fill"),
        Item(tab: .videos, title: "मेरी वीडियो", icon: "film.stack.fill"),
        Item(tab: .web, title: "वेब", icon: "globe"),
        Item(tab: .settings, title: "सेटिंग", icon: "gearshape.fill"),
    ]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let isOn = selected == item.tab
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) { selected = item.tab }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.icon)
                            .font(.system(size: 18, weight: .semibold))
                            .symbolEffect(.bounce, value: isOn)
                        Text(item.title)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(isOn ? Theme.accent : Theme.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background {
                        if isOn {
                            Capsule()
                                .fill(Theme.accent.opacity(0.16))
                                .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1))
                                .matchedGeometryEffect(id: "tabpill", in: ns)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle(scale: 0.92))
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(6)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Theme.deep.opacity(0.55), in: Capsule())
        .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.28), Theme.rim, .white.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }
}

// MARK: - 3D prism hero (v2: real Blender glass prism)

/// The glass prism is drawn live by a Metal shader (Prism.metal: the "A" ring ray traced with
/// refraction, internal bounces and rainbow dispersion), so it can be turned any way by touch.
/// It idles with a slow spin; drag turns it left/right and up/down, all the way round, around
/// its own centre; a flick keeps spinning and then it eases back upright. A tap gives it a spin.
final class PrismSpin {
    static let idleSpeed = 0.55
    private(set) var yaw = -0.35
    private(set) var pitch = 0.0
    private var yawVel = PrismSpin.idleSpeed
    private var pitchVel = 0.0
    private var last = 0.0
    private(set) var dragging = false
    private var lastDrag = CGSize.zero
    private var lastDragTime = 0.0
    private var moved = false

    func step(_ t: Double) {
        let dt = min(0.05, max(0, t - last))
        last = t
        guard !dragging else { return }
        yaw += yawVel * dt
        yawVel += (Self.idleSpeed - yawVel) * (1 - exp(-1.1 * dt))
        let upright = (pitch / (2 * .pi)).rounded() * 2 * .pi
        pitchVel += (-16 * (pitch - upright) - 6.5 * pitchVel) * dt
        pitch += pitchVel * dt
    }

    func dragChanged(_ translation: CGSize, width: CGFloat) {
        let now = CACurrentMediaTime()
        if !dragging { dragging = true; moved = false; lastDrag = .zero; lastDragTime = now; yawVel = 0; pitchVel = 0 }
        let k = Double.pi / Double(max(120, width * 0.55))
        let dx = Double(translation.width - lastDrag.width), dy = Double(translation.height - lastDrag.height)
        if abs(translation.width) + abs(translation.height) > 6 { moved = true }
        yaw += dx * k
        pitch += dy * k
        let dt = max(0.008, now - lastDragTime)
        yawVel = yawVel * 0.4 + 0.6 * (dx * k / dt)
        pitchVel = pitchVel * 0.4 + 0.6 * (dy * k / dt)
        lastDrag = translation
        lastDragTime = now
    }

    func dragEnded() {
        dragging = false
        if !moved { yawVel += 7 }      // a tap: give it a spin
        yawVel = max(-14, min(14, yawVel))
        pitchVel = max(-14, min(14, pitchVel))
        last = CACurrentMediaTime()
    }

    /// 18 floats for the shader: world->object then object->world rotation, column-major.
    var shaderMatrix: [Float] {
        let cy = cos(yaw), sy = sin(yaw), cp = cos(pitch), sp = sin(pitch)
        // R = Rx(pitch) * Ry(yaw), object -> world, row-major
        let r: [Double] = [cy, 0, sy,
                           sp * sy, cp, -sp * cy,
                           -cp * sy, sp, cp * cy]
        let rowMajor = r.map(Float.init)
        let colMajor = [r[0], r[3], r[6], r[1], r[4], r[7], r[2], r[5], r[8]].map(Float.init)
        return rowMajor + colMajor   // rot = R^T (col-major of R^T == row-major of R), rotT = R
    }
}

/// Redrawn ~30 times a second only while on screen (and while the prism is moving); a still
/// picture with Reduce Motion or Low Power Mode.
struct PrismHeroView: View {
    var sourceLabel: String
    var targetLabel: String
    var outGlyphs: [String] = ["अ", "हिं", "व", "नी", "दी", "भा"]
    var onPickLanguage: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var onScreen = false
    @State private var spin = PrismSpin()
    @State private var width: CGFloat = 360

    private var still: Bool { reduceMotion || ProcessInfo.processInfo.isLowPowerModeEnabled }

    var body: some View {
        ZStack(alignment: .bottom) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !onScreen || still || scenePhase != .active)) { tl in
                let now = tl.date.timeIntervalSinceReferenceDate
                let t = still ? 0.5 : CGFloat(now.truncatingRemainder(dividingBy: 3600))
                Canvas { ctx, size in
                    if !still { spin.step(CACurrentMediaTime()) }
                    PrismRenderer.draw(&ctx, size: size, t: t, rotation: spin.shaderMatrix, outGlyphs: outGlyphs)
                }
            }
            .background(GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { _, w in width = w } })
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in spin.dragChanged(v.translation, width: width) }
                    .onEnded { _ in spin.dragEnded() }
            )
            Button { onPickLanguage?() } label: {
                HStack(spacing: 6) {
                    Text("\(sourceLabel) → \(targetLabel)")
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(Color(hex: 0x0E1530, alpha: 0.82), in: Capsule())
                .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color(hex: 0x6E8BFF), Color(hex: 0xB98CFF), Color(hex: 0xFF8A9E)],
                                                               startPoint: .leading, endPoint: .trailing), lineWidth: 1.2))
                .shadow(color: Color(hex: 0x6E8BFF, alpha: 0.4), radius: 8)
            }
            .buttonStyle(PressScaleStyle())
            .padding(.bottom, 10)
            .accessibilityLabel("डब की भाषा: \(targetLabel)। बदलने के लिए दबाएँ")
        }
        .frame(maxWidth: .infinity)
        .background(
            RadialGradient(colors: [Color(hex: 0x1B2D63), Color(hex: 0x0E1834), Color(hex: 0x080E20)],
                           center: .center, startRadius: 0, endRadius: 260)
        )
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(LinearGradient(colors: [Color(hex: 0xA9C4FF, alpha: 0.38), Color(hex: 0xA9C4FF, alpha: 0.12)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1)
        )
        .shadow(color: Color(hex: 0x2F6BFF, alpha: 0.18), radius: 24, y: 10)
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(sourceLabel) से \(targetLabel) में डब — त्रिकोण को उँगली से घुमा सकते हैं")
    }
}

private enum PrismRenderer {
    static let inGlyphs = ["A", "あ", "中", "A", "あ", "中", "A", "中", "あ", "A"]
    static let inColors: [Color] = [Color(hex: 0x9CC0FF), Color(hex: 0xFF9EC7), .white, Color(hex: 0x8FB4FF), Color(hex: 0xFFB3D1)]
    static let streamColors: [Color] = [Color(hex: 0xFF8FB8), Color(hex: 0x8FB4FF), .white, Color(hex: 0xFFC08F), Color(hex: 0x7FE3FF), Color(hex: 0xB98CFF)]
    static let rainbow: [Color] = [Color(hex: 0xFF6B9A), Color(hex: 0xFFC56B), Color(hex: 0x7CFFB2), Color(hex: 0x6BC6FF), Color(hex: 0x7D7BFF)]
    static let lanes: [CGFloat] = [-0.45, 0.25, -0.1, 0.45, -0.3, 0.1]

    static func frac(_ v: CGFloat) -> CGFloat { v - floor(v) }
    static func ease(_ p: CGFloat, _ e: CGFloat = 2.4) -> CGFloat { 1 - pow(1 - p, e) }
    static func clamp01(_ v: CGFloat) -> CGFloat { max(0, min(1, v)) }

    static func draw(_ ctx: inout GraphicsContext, size: CGSize, t: CGFloat, rotation: [Float], outGlyphs: [String]) {
        let w = size.width, h = size.height, k = h / 214
        let cx = w * 0.5, cy = h * 0.43, s = h * 0.98
        let entry = CGPoint(x: cx - s * 0.07, y: cy + s * 0.10)
        let exit = CGPoint(x: cx + s * 0.08, y: cy - s * 0.02)
        let ring = CGPoint(x: w * 0.80, y: h * 0.46)

        var add = ctx
        add.blendMode = .plusLighter

        // light streams converging on the entry point
        for i in 0..<10 {
            let y0 = h * (0.12 + CGFloat(i) * 0.082)
            let col = streamColors[i % streamColors.count]
            let a = 0.18 + 0.14 * sin(t * 2.3 + CGFloat(i) * 1.7)
            var path = Path()
            path.move(to: CGPoint(x: 0, y: y0))
            path.addQuadCurve(to: entry, control: CGPoint(x: w * 0.2, y: y0 + (entry.y - y0) * 0.3))
            let g = Gradient(stops: [.init(color: .clear, location: 0),
                                     .init(color: col.opacity(clamp01(a * 0.6)), location: 0.7),
                                     .init(color: col.opacity(clamp01(a + 0.25)), location: 1)])
            add.stroke(path, with: .linearGradient(g, startPoint: CGPoint(x: 0, y: y0), endPoint: entry),
                       style: StrokeStyle(lineWidth: (0.9 + CGFloat(i % 3) * 0.35) * k, lineCap: .round))
        }
        for i in 0..<22 {
            let p = frac(t * 0.26 + CGFloat(i) / 22)
            let y0 = h * (0.1 + CGFloat((i * 53) % 80) / 100)
            let r = (0.8 + CGFloat(i % 3) * 0.5) * k
            let pt = CGPoint(x: entry.x * p, y: y0 + (entry.y - y0) * p * p)
            add.fill(Path(ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)),
                     with: .color(streamColors[i % streamColors.count].opacity(clamp01(0.8 * sin(.pi * p)))))
        }

        ripples(&add, t: t, c: ring, h: h, k: k)

        for (i, col) in rainbow.enumerated() {
            let spread = CGFloat(i - 2) * h * 0.05
            var path = Path()
            path.move(to: exit)
            path.addQuadCurve(to: CGPoint(x: ring.x - h * 0.06, y: ring.y + spread),
                              control: CGPoint(x: (exit.x + ring.x) / 2, y: exit.y + spread * 0.5))
            add.stroke(path, with: .linearGradient(Gradient(colors: [col.opacity(clamp01(0.40 + 0.12 * sin(t * 3 + CGFloat(i)))), Color(hex: 0x3F8BFF, alpha: 0)]),
                                                   startPoint: exit, endPoint: ring),
                       lineWidth: 1.3 * k)
        }

        // platform
        let py = h * 0.855
        ctx.fill(Path(ellipseIn: CGRect(x: cx - w * 0.3, y: py - w * 0.039, width: w * 0.6, height: w * 0.078)),
                 with: .radialGradient(Gradient(colors: [Color(hex: 0x4F86FF, alpha: 0.45), Color(hex: 0x274A9E, alpha: 0)]),
                                       center: CGPoint(x: cx, y: py), startRadius: 0, endRadius: w * 0.3))
        let r1 = min(w * 0.21, h * 0.36), r2 = min(w * 0.24, h * 0.41)
        add.stroke(Path(ellipseIn: CGRect(x: cx - r1, y: py - h * 0.035, width: r1 * 2, height: h * 0.07)),
                   with: .color(Color(hex: 0x6EA0FF, alpha: 0.75)), lineWidth: 1.2 * k)
        add.stroke(Path(ellipseIn: CGRect(x: cx - r2, y: py + 2 * k - h * 0.042, width: r2 * 2, height: h * 0.084)),
                   with: .color(Color(hex: 0xFF8ABE, alpha: 0.35)), lineWidth: 0.8 * k)
        // glow behind the prism
        let gr = s * 0.55
        add.fill(Path(ellipseIn: CGRect(x: cx - gr, y: cy - gr, width: gr * 2, height: gr * 2)),
                 with: .radialGradient(Gradient(colors: [Color(hex: 0x4678FF, alpha: 0.30), Color(hex: 0x4678FF, alpha: 0)]),
                                       center: CGPoint(x: cx, y: cy), startRadius: 0, endRadius: gr))

        // the live glass prism (Metal shader); its square is 1.25x the old picture so any turn fits
        let p = h * 0.80 * 1.25
        let box = CGRect(x: cx - p / 2, y: cy + h * 0.018 - p / 2, width: p, height: p)
        let prism = ShaderLibrary.vdPrismFill(.float2(box.origin), .float2(box.size), .floatArray(rotation))
        add.fill(Path(box), with: .shader(prism))

        // words flying in and vanishing into the prism
        var pulse: CGFloat = 0
        let n = CGFloat(inGlyphs.count)
        for (i, g) in inGlyphs.enumerated() {
            let p = frac(t * 0.15 + CGFloat(i) / n)
            if p > 0.9 { pulse = max(pulse, (p - 0.9) / 0.1) }
            let y0 = h * (0.14 + 0.72 * CGFloat((i * 37) % 100) / 100)
            let x = w * 0.03 + (entry.x - w * 0.03) * p
            let y = y0 + (entry.y - y0) * p * p
            let absorb = clamp01((1 - p) / 0.28)
            let a = clamp01(p / 0.15) * absorb
            guard a > 0.02 else { continue }
            let col = inColors[i % inColors.count]
            var c = ctx
            c.opacity = a
            c.addFilter(.shadow(color: col.opacity(0.9), radius: 5 * k))
            let sizePt = (13 + CGFloat(i % 4) * 4) * k * (0.35 + 0.65 * absorb)
            let txt = c.resolve(Text(g).font(.system(size: sizePt, weight: .semibold)).foregroundColor(absorb < 1 ? .white : col))
            c.draw(txt, at: CGPoint(x: x, y: y))
        }

        // flash where the light enters + the light passing through the glass
        let hr = (14 + 10 * pulse) * k
        add.fill(Path(ellipseIn: CGRect(x: entry.x - hr, y: entry.y - hr, width: hr * 2, height: hr * 2)),
                 with: .radialGradient(Gradient(stops: [.init(color: .white.opacity(0.95), location: 0),
                                                        .init(color: Color(hex: 0xFFDCF0, alpha: 0.55), location: 0.25),
                                                        .init(color: Color(hex: 0xFFC8E6, alpha: 0), location: 1)]),
                                       center: entry, startRadius: 0, endRadius: hr))
        var starPath = Path()
        starPath.move(to: CGPoint(x: entry.x - hr * 1.3, y: entry.y)); starPath.addLine(to: CGPoint(x: entry.x + hr * 1.3, y: entry.y))
        starPath.move(to: CGPoint(x: entry.x, y: entry.y - hr * 0.8)); starPath.addLine(to: CGPoint(x: entry.x, y: entry.y + hr * 0.8))
        add.stroke(starPath, with: .color(.white.opacity(clamp01(0.55 + 0.35 * pulse))), lineWidth: k)
        var beam = Path()
        beam.move(to: entry); beam.addLine(to: exit)
        let through = GraphicsContext.Shading.linearGradient(Gradient(colors: [.white.opacity(0.22), Color(hex: 0x78BEFF, alpha: 0.10)]),
                                                             startPoint: entry, endPoint: exit)
        add.stroke(beam, with: through, lineWidth: 6 * k)
        add.stroke(beam, with: through, lineWidth: 1.2 * k)

        // Hindi words: born at the exit, drift out and sink into the ripples
        let m = CGFloat(outGlyphs.count)
        for (i, g) in outGlyphs.enumerated() {
            let p = frac(t * 0.14 + CGFloat(i) / m)
            let lane = lanes[i % lanes.count]
            let tx = ring.x + lane * h * 0.12, ty = ring.y + lane * h * 0.62
            let e = ease(p, 1.7)
            let x = exit.x + (tx - exit.x) * e
            let y = exit.y + (ty - exit.y) * e - sin(.pi * p) * h * 0.04
            let born = clamp01(p / 0.18), sink = clamp01((1 - p) / 0.3)
            let a = born * sink
            guard a > 0.02 else { continue }
            var c = ctx
            c.opacity = a
            c.addFilter(.shadow(color: Theme.cyan, radius: (5 + 6 * (1 - sink)) * k))
            let sizePt = (21 + CGFloat(i % 3) * 4) * k * (0.45 + 0.55 * born) * (0.85 + 0.15 * sink)
            let txt = c.resolve(Text(g).font(.system(size: sizePt, weight: .heavy)).foregroundColor(Color(hex: 0xF2FAFF)))
            c.draw(txt, at: CGPoint(x: x, y: y))
        }
    }

    /// Water-drop ripples: start small and fast, slow down, thin out and fade, with an echo ring.
    private static func ripples(_ ctx: inout GraphicsContext, t: CGFloat, c: CGPoint, h: CGFloat, k: CGFloat) {
        let period: CGFloat = 0.85, life: CGFloat = 3.4, rMax = h * 0.62
        var n = Int(floor((t - life) / period))
        let last = Int(floor(t / period))
        while n <= last {
            let age = t - CGFloat(n) * period
            if age >= 0 && age <= life {
                let p = age / life
                let r = rMax * (0.08 + 0.92 * ease(p))
                let a = pow(1 - p, 1.6)
                let wob = 0.012 * sin(age * 9 + CGFloat(n))
                for layer in 0..<2 {
                    let dr: CGFloat = layer == 0 ? 0 : -h * 0.045
                    let wd: CGFloat = layer == 0 ? 2.2 : 1.0
                    let al: CGFloat = layer == 0 ? 1 : 0.5
                    let rr = r + dr * (1 - p * 0.5)
                    if rr <= 2 { continue }
                    let rx = rr * (0.72 + wob), ry = rr * (1 - wob)
                    let oval = Path(ellipseIn: CGRect(x: c.x - rx, y: c.y - ry, width: rx * 2, height: ry * 2))
                    ctx.stroke(oval, with: .color(Color(hex: 0x3FA3FF).opacity(clamp01(0.10 * a * al))), lineWidth: wd * 4.5 * k)
                    ctx.stroke(oval, with: .color(Color(hex: 0x6EBEFF).opacity(clamp01(0.75 * a * al))), lineWidth: wd * k * (1 - p * 0.5))
                }
            }
            n += 1
        }
        let cr = h * 0.16
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - cr, y: c.y - cr, width: cr * 2, height: cr * 2)),
                 with: .radialGradient(Gradient(colors: [Color(hex: 0x3FD3FF, alpha: 0.30), Color(hex: 0x3FD3FF, alpha: 0)]),
                                       center: c, startRadius: 0, endRadius: cr))
    }
}
