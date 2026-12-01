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
            Text("ऑन-डिवाइस AI")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text)
        }
        .padding(.horizontal, 12)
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

// MARK: - 3D prism hero

/// Words in many scripts stream into a slowly turning glass prism and come out as Hindi riding
/// blue sound rings. Redrawn ~30 times a second only while on screen (heat-friendly), still
/// when Reduce Motion is on. Drag on it to tilt the whole card in 3D.
struct PrismHeroView: View {
    var sourceLabel: String
    var targetLabel: String
    var outGlyphs: [String] = ["अ", "हिं", "व", "व", "नी", "अ"]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var onScreen = false
    @State private var tilt: CGSize = .zero

    var body: some View {
        ZStack(alignment: .bottom) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !onScreen || reduceMotion || scenePhase != .active)) { tl in
                let t = CGFloat(tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600))
                Canvas { ctx, size in
                    PrismRenderer.draw(&ctx, size: size, t: reduceMotion ? 2.0 : t, outGlyphs: outGlyphs)
                }
            }
            Text("\(sourceLabel) → \(targetLabel) • लाइव")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color(hex: 0x0E1530, alpha: 0.82), in: Capsule())
                .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color(hex: 0x6E8BFF), Color(hex: 0xB98CFF), Color(hex: 0xFF8A9E)],
                                                               startPoint: .leading, endPoint: .trailing), lineWidth: 1.2))
                .shadow(color: Color(hex: 0x6E8BFF, alpha: 0.4), radius: 8)
                .padding(.bottom, 12)
        }
        .frame(height: 214)
        .frame(maxWidth: .infinity)
        .background(
            RadialGradient(colors: [Color(hex: 0x1B2D63), Color(hex: 0x0E1834), Color(hex: 0x0A1022)],
                           center: .center, startRadius: 0, endRadius: 260)
        )
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(LinearGradient(colors: [Color(hex: 0xA9C4FF, alpha: 0.38), Color(hex: 0xA9C4FF, alpha: 0.12)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1)
        )
        .shadow(color: Color(hex: 0x2F6BFF, alpha: 0.18), radius: 24, y: 10)
        .rotation3DEffect(.degrees(Double(-tilt.height / 14)), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
        .rotation3DEffect(.degrees(Double(tilt.width / 12)), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { v in
                    tilt = CGSize(width: max(-90, min(90, v.translation.width)), height: max(-70, min(70, v.translation.height)))
                }
                .onEnded { _ in withAnimation(.spring(response: 0.6, dampingFraction: 0.55)) { tilt = .zero } }
        )
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(sourceLabel) से \(targetLabel) में लाइव डब")
    }
}

private struct V3 {
    var x: CGFloat, y: CGFloat, z: CGFloat
}

private enum PrismRenderer {
    static let inGlyphs = ["A", "あ", "中", "A", "あ", "中", "A", "中", "あ", "A"]
    static let inColors: [Color] = [.white, Color(hex: 0xFF9EC7), Color(hex: 0x8FB4FF), Color(hex: 0xBFD3FF), Color(hex: 0xFFB3D1)]
    static let streamColors: [Color] = [Color(hex: 0xFF8FB8), Color(hex: 0x8FB4FF), .white, Color(hex: 0xFFC08F), Color(hex: 0x7FE3FF)]
    static let rainbow: [Color] = [Color(hex: 0xFF6B9A), Color(hex: 0xFFC56B), Color(hex: 0x7CFFB2), Color(hex: 0x6BC6FF), Color(hex: 0x7D7BFF)]
    static let spots: [CGPoint] = [CGPoint(x: 0.68, y: 0.20), CGPoint(x: 0.62, y: 0.44), CGPoint(x: 0.84, y: 0.36),
                                   CGPoint(x: 0.64, y: 0.66), CGPoint(x: 0.78, y: 0.62), CGPoint(x: 0.74, y: 0.86)]

    static func draw(_ ctx: inout GraphicsContext, size: CGSize, t: CGFloat, outGlyphs: [String]) {
        let w = size.width, h = size.height
        let cx = w * 0.5, cy = h * 0.46
        let prismLeft = CGPoint(x: cx - w * 0.11, y: cy + h * 0.02)
        let prismRight = CGPoint(x: cx + w * 0.10, y: cy - h * 0.02)
        let ringCenter = CGPoint(x: w * 0.80, y: cy)

        inStreams(&ctx, t: t, w: w, h: h, target: prismLeft)
        rings(&ctx, t: t, c: ringCenter, h: h)
        platform(&ctx, c: CGPoint(x: cx, y: h * 0.80), w: w)
        prism(&ctx, t: t, c: CGPoint(x: cx, y: cy), height: h * 0.64)
        outBeams(&ctx, t: t, from: prismRight, to: ringCenter, h: h)

        // glyphs converging on the prism from the left
        let n = inGlyphs.count
        for (i, g) in inGlyphs.enumerated() {
            let p = (t * 0.16 + CGFloat(i) / CGFloat(n)).truncatingRemainder(dividingBy: 1)
            let startY = h * (0.12 + 0.76 * CGFloat((i * 37) % 100) / 100)
            let x = w * 0.04 + (prismLeft.x - w * 0.04) * p
            let y = startY + (prismLeft.y - startY) * (p * p)
            let a = max(0, min(1, sin(.pi * p))) * (1 - p * 0.35)
            guard a > 0.02 else { continue }
            var c = ctx
            c.opacity = a
            c.addFilter(.shadow(color: inColors[i % inColors.count].opacity(0.9), radius: 5))
            let txt = c.resolve(Text(g).font(.system(size: 13 + CGFloat(i % 4) * 4, weight: .semibold)).foregroundColor(.white))
            c.draw(txt, at: CGPoint(x: x, y: y))
        }
        // Hindi glyphs bobbing on the rings
        for (i, g) in outGlyphs.prefix(spots.count).enumerated() {
            let s = spots[i]
            let bob = sin(t * 1.6 + CGFloat(i) * 1.3) * h * 0.025
            var c = ctx
            c.opacity = 0.75 + 0.25 * sin(t * 2.1 + CGFloat(i))
            c.addFilter(.shadow(color: Theme.cyan, radius: 7))
            let txt = c.resolve(Text(g).font(.system(size: 24 + CGFloat(i % 3) * 5, weight: .heavy)).foregroundColor(Color(hex: 0xDDF4FF)))
            c.draw(txt, at: CGPoint(x: w * s.x, y: h * s.y + bob))
        }
    }

    private static func inStreams(_ ctx: inout GraphicsContext, t: CGFloat, w: CGFloat, h: CGFloat, target: CGPoint) {
        for i in 0..<9 {
            let y0 = h * (0.15 + CGFloat(i) * 0.085)
            var path = Path()
            path.move(to: CGPoint(x: w * 0.02, y: y0))
            path.addQuadCurve(to: target, control: CGPoint(x: w * 0.22, y: y0 + (target.y - y0) * 0.35))
            let shimmer = 0.10 + 0.10 * sin(t * 2.2 + CGFloat(i))
            ctx.stroke(path,
                       with: .linearGradient(Gradient(colors: [.clear, streamColors[i % streamColors.count].opacity(shimmer + 0.12)]),
                                             startPoint: CGPoint(x: w * 0.02, y: y0), endPoint: target),
                       style: StrokeStyle(lineWidth: 0.7, lineCap: .round))
        }
        for i in 0..<18 {
            let p = (t * 0.22 + CGFloat(i) / 18).truncatingRemainder(dividingBy: 1)
            let y0 = h * (0.1 + CGFloat((i * 53) % 80) / 100)
            let x = w * 0.02 + (target.x - w * 0.02) * p
            let y = y0 + (target.y - y0) * p * p
            let r = 0.7 + CGFloat(i % 3) * 0.45
            ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                     with: .color(streamColors[i % streamColors.count].opacity(0.7 * max(0, sin(.pi * p)))))
        }
    }

    private static func rings(_ ctx: inout GraphicsContext, t: CGFloat, c: CGPoint, h: CGFloat) {
        let gap = h * 0.11
        let shift = (t * gap * 0.55).truncatingRemainder(dividingBy: gap)
        for k in 0..<6 {
            let r = h * 0.10 + CGFloat(k) * gap + shift
            let a = max(0, min(1, 1 - r / (h * 0.78)))
            let rect = CGRect(x: c.x - r * 0.62, y: c.y - r, width: r * 1.24, height: r * 2)
            ctx.stroke(Path(ellipseIn: rect), with: .color(Color(hex: 0x3F8BFF).opacity(0.55 * a)), lineWidth: 1.1)
            ctx.stroke(Path(ellipseIn: rect.insetBy(dx: -1.5, dy: -1.5)), with: .color(Theme.cyan.opacity(0.12 * a)), lineWidth: 3.5)
        }
    }

    private static func platform(_ ctx: inout GraphicsContext, c: CGPoint, w: CGFloat) {
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - w * 0.30, y: c.y - w * 0.035, width: w * 0.60, height: w * 0.07)),
                 with: .radialGradient(Gradient(colors: [Color(hex: 0x4F86FF, alpha: 0.4), .clear]),
                                       center: c, startRadius: 0, endRadius: w * 0.30))
        ctx.stroke(Path(ellipseIn: CGRect(x: c.x - w * 0.22, y: c.y - w * 0.02, width: w * 0.44, height: w * 0.04)),
                   with: .color(Color(hex: 0x5C93FF, alpha: 0.67)), lineWidth: 0.8)
    }

    private static func outBeams(_ ctx: inout GraphicsContext, t: CGFloat, from: CGPoint, to: CGPoint, h: CGFloat) {
        for (i, col) in rainbow.enumerated() {
            let spread = CGFloat(i - 2) * h * 0.06
            var path = Path()
            path.move(to: from)
            path.addQuadCurve(to: CGPoint(x: to.x - h * 0.15, y: to.y + spread),
                              control: CGPoint(x: (from.x + to.x) / 2, y: from.y + spread * 0.5))
            let a = 0.35 + 0.15 * sin(t * 3 + CGFloat(i))
            ctx.stroke(path,
                       with: .linearGradient(Gradient(colors: [col.opacity(a), Color(hex: 0x3F8BFF, alpha: 0.05)]),
                                             startPoint: from, endPoint: to),
                       style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        }
    }

    /// A triangular glass prism turning slowly in 3D, with a triangular window through it.
    private static func prism(_ ctx: inout GraphicsContext, t: CGFloat, c: CGPoint, height: CGFloat) {
        let r3: CGFloat = 1.7320508
        let side = height / (r3 / 2) * 0.86
        func tri(_ s: CGFloat) -> [V3] {
            let hh = s * r3 / 2
            return [V3(x: 0, y: -hh * 2 / 3, z: 0), V3(x: -s / 2, y: hh / 3, z: 0), V3(x: s / 2, y: hh / 3, z: 0)]
        }
        let depth = side * 0.36
        let yaw = 0.55 * sin(t * 0.45) + 0.25
        let pitch = -0.18 + 0.05 * sin(t * 0.7)
        let outer = tri(side)
        let inner = tri(side * 0.42).map { V3(x: $0.x, y: $0.y + side * 0.06, z: $0.z) }

        func rot(_ p: V3, _ z: CGFloat) -> V3 {
            let x1 = p.x * cos(yaw) + z * sin(yaw)
            let z1 = -p.x * sin(yaw) + z * cos(yaw)
            let y2 = p.y * cos(pitch) - z1 * sin(pitch)
            let z2 = p.y * sin(pitch) + z1 * cos(pitch)
            return V3(x: x1, y: y2, z: z2)
        }
        let f = height * 3.2
        func proj(_ p: V3) -> CGPoint {
            let k = f / (f + p.z)
            return CGPoint(x: c.x + p.x * k, y: c.y + p.y * k)
        }

        let front = outer.map { rot($0, -depth / 2) }
        let back = outer.map { rot($0, depth / 2) }
        let frontIn = inner.map { rot($0, -depth / 2) }

        var faces: [(pts: [V3], kind: Int)] = [(back, 0)]
        for i in 0..<3 {
            let j = (i + 1) % 3
            faces.append(([front[i], front[j], back[j], back[i]], 1 + i))
        }
        faces.append((front, 9))
        func avgZ(_ pts: [V3]) -> CGFloat { pts.reduce(0) { $0 + $1.z } / CGFloat(pts.count) }
        faces.sort { avgZ($0.pts) > avgZ($1.pts) }

        // glow behind the prism
        let gr = height * 0.9
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - gr, y: c.y - gr, width: gr * 2, height: gr * 2)),
                 with: .radialGradient(Gradient(colors: [Color(hex: 0x3D7BFF, alpha: 0.33), .clear]), center: c, startRadius: 0, endRadius: gr))

        for face in faces {
            let pts = face.pts.map(proj)
            var path = Path()
            path.addLines(pts)
            path.closeSubpath()
            let light = max(0.15, min(1, 0.5 - avgZ(face.pts) / (depth * 2)))
            let shading: GraphicsContext.Shading
            switch face.kind {
            case 9:
                shading = .linearGradient(Gradient(colors: [.white.opacity(0.16 * light + 0.06), Color(hex: 0x9FC3FF, alpha: 0.10), Color(hex: 0xFFB8E0, alpha: 0.10)]),
                                          startPoint: pts[0], endPoint: pts[2])
            case 0:
                shading = .linearGradient(Gradient(colors: [Color(hex: 0x6FA0FF, alpha: 0.10), Color(hex: 0xB98CFF, alpha: 0.08)]),
                                          startPoint: pts[0], endPoint: pts[1])
            default:
                shading = .linearGradient(Gradient(colors: [.white.opacity(0.22 * light), Color(hex: 0x7FB2FF).opacity(0.12 * light), Color(hex: 0xFF9ED2).opacity(0.10 * light)]),
                                          startPoint: pts[0], endPoint: pts[2])
            }
            ctx.fill(path, with: shading)
            ctx.stroke(path, with: .color(Color(hex: 0x9FC6FF, alpha: 0.22)), lineWidth: 3.5)
            ctx.stroke(path, with: .color(.white.opacity(0.55 + 0.35 * light)), lineWidth: 1)
        }

        // the triangular window with a refraction rainbow inside it
        let win = frontIn.map(proj)
        var winPath = Path()
        winPath.addLines(win)
        winPath.closeSubpath()
        ctx.fill(winPath, with: .color(Color(hex: 0x0B1430, alpha: 0.75)))
        ctx.fill(winPath, with: .linearGradient(Gradient(colors: [Color(hex: 0xFF6B9A, alpha: 0), Color(hex: 0xFF6B9A, alpha: 0.33),
                                                                  Color(hex: 0xFFD36B, alpha: 0.33), Color(hex: 0x7CFFB2, alpha: 0.33),
                                                                  Color(hex: 0x6BC6FF, alpha: 0.33), .clear]),
                                                startPoint: win[1], endPoint: win[2]))
        ctx.stroke(winPath, with: .color(.white.opacity(0.85)), lineWidth: 1)

        // a bright glint travelling up the front edge
        let g = (t * 0.35).truncatingRemainder(dividingBy: 1)
        let e0 = proj(front[1]), e1 = proj(front[0])
        let gp = CGPoint(x: e0.x + (e1.x - e0.x) * g, y: e0.y + (e1.y - e0.y) * g)
        ctx.fill(Path(ellipseIn: CGRect(x: gp.x - 9, y: gp.y - 9, width: 18, height: 18)),
                 with: .radialGradient(Gradient(colors: [.white.opacity(0.9), .clear]), center: gp, startRadius: 0, endRadius: 9))
    }
}
