import AVFoundation
import SwiftUI
import UIKit

/// Keeps the screen from auto-locking while a video is on a playback screen. Reference-counted so
/// that pushing from one player to another (brief overlap of onAppear/onDisappear) never lets the
/// idle timer switch back on mid-playback.
@MainActor
enum KeepAwake {
    private static var count = 0
    static func acquire() {
        count += 1
        UIApplication.shared.isIdleTimerDisabled = true
    }
    static func release() {
        count = max(0, count - 1)
        if count == 0 { UIApplication.shared.isIdleTimerDisabled = false }
    }
}

extension View {
    /// While this view is on screen, the phone will not dim or lock itself.
    func keepScreenAwake() -> some View {
        self.onAppear { KeepAwake.acquire() }
            .onDisappear { KeepAwake.release() }
    }
}

/// Consistent cinema-dark theme with a single accent colour and comfortable Devanagari contrast.
enum Theme {
    static let accent = Color(red: 0.13, green: 0.78, blue: 0.66)       // single brand accent (#21C7A8)
    static let onAccent = Color(red: 0.02, green: 0.11, blue: 0.10)
    static let deep = Color(red: 0.05, green: 0.06, blue: 0.08)         // obsidian player background (#0D0F14)
    static let card = Color(red: 0.10, green: 0.12, blue: 0.16)         // elevated surface (#1A1F29)
    static let elevated = Color(red: 0.15, green: 0.18, blue: 0.23)     // interactive chip/control surface
    static let border = Color.white.opacity(0.08)
    static let gold = Color(red: 0.96, green: 0.75, blue: 0.32)         // reserved for warning/error alerts
}

/// Share sheet wrapper so swipeActions and context menus can reliably share local video files.
struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct ShareableURL: Identifiable {
    let id = UUID()
    let url: URL
}

/// Small, always-visible dub status pill overlaid on a corner of the video player.
struct DubStatusPill: View {
    @ObservedObject var engine: DubEngine
    var dubEnabled: Bool
    var waitingForDub: Bool
    var targetLanguage: DubLanguage

    var body: some View {
        HStack(spacing: 6) {
            if !dubEnabled {
                Circle()
                    .fill(Color.white.opacity(0.38))
                    .frame(width: 6, height: 6)
                Text("डब बंद")
                    .foregroundStyle(.white.opacity(0.75))
            } else if waitingForDub {
                ProgressView()
                    .controlSize(.mini)
                    .tint(Theme.accent)
                    .scaleEffect(0.8)
                Text("डब तैयार हो रहा है…")
                    .foregroundStyle(.white)
            } else {
                Circle()
                    .fill(engine.current != nil ? Theme.accent : Theme.accent.opacity(0.68))
                    .frame(width: 7, height: 7)
                Text(engine.current != nil ? "\(targetLanguage.hindiName) डब · बोल रहा है" : "\(targetLanguage.hindiName) डब")
                    .foregroundStyle(.white.opacity(0.92))
            }
        }
        .font(.system(size: 11.5, weight: .semibold))
        .lineLimit(1)
        .padding(.horizontal, 9)
        .padding(.vertical, 4.5)
        .background(.black.opacity(0.62), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(dubEnabled ? Theme.accent.opacity(0.4) : Color.white.opacity(0.15), lineWidth: 0.8)
        )
        .allowsHitTesting(false)
    }
}

/// Optional debug overlay ("डब लैग दिखाओ" in Settings) showing average lag (`line.start` vs actual audio start).
struct DubLagOverlay: View {
    @ObservedObject var engine: DubEngine

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "gauge.with.needle")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Theme.accent)
            if engine.spokenLineCount > 0 {
                Text(String(format: "लैग: %.2fs (%+.2fs) · बफ़र %d",
                            engine.avgLagSeconds,
                            engine.lastLagDeltaSeconds,
                            engine.prefetchedReadyCount))
            } else {
                Text("लैग: — · बफ़र \(engine.prefetchedReadyCount)")
            }
        }
        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
        .foregroundStyle(.white.opacity(0.92))
        .lineLimit(1)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.black.opacity(0.68), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.35), lineWidth: 0.8))
        .allowsHitTesting(false)
    }
}

/// The strip under the video: the line being spoken, plus status / warnings.
struct DubStrip: View {
    @ObservedObject var engine: DubEngine
    var status: String
    var warning: String?
    var note: String? = nil
    var showSource = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let line = engine.current {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "waveform")
                        .foregroundStyle(Theme.accent)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(line.text)
                            .font(.system(size: 17.5, weight: .semibold))
                            .lineSpacing(4)
                            .foregroundStyle(.white)
                        if showSource && !line.source.isEmpty {
                            Text(line.source)
                                .font(.footnote)
                                .lineSpacing(2)
                                .foregroundStyle(.white.opacity(0.62))
                        }
                    }
                    Spacer(minLength: 0)
                    if engine.slowed {
                        Text("धीमा")
                            .font(.caption2.bold())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Theme.elevated, in: Capsule())
                            .foregroundStyle(Theme.accent)
                    }
                }
            } else if !status.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().tint(Theme.accent)
                    Text(status)
                        .font(.subheadline)
                        .lineSpacing(3)
                        .foregroundStyle(.white.opacity(0.88))
                }
            } else {
                Text("डब तैयार — वीडियो चलाइए")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.62))
            }
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .lineSpacing(2)
                    .foregroundStyle(Theme.gold)
            }
            if let note {
                Text(note)
                    .font(.footnote)
                    .lineSpacing(2)
                    .foregroundStyle(.white.opacity(0.78))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 70, alignment: .leading)
        .background(Theme.card)
    }
}

/// Menu to switch the dub language from anywhere (touch target ≥ 44 pt).
struct LanguageMenu: View {
    @EnvironmentObject var state: AppState
    var changed: () -> Void = {}

    var body: some View {
        Menu {
            Picker("भाषा", selection: Binding(get: { state.target }, set: { state.target = $0; changed() })) {
                ForEach(DubLanguage.allCases) { l in Text("\(l.name) — \(l.hindiName)").tag(l) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "globe")
                Text(state.target.name)
                    .font(.subheadline.weight(.semibold))
            }
            .frame(minHeight: 44)
        }
    }
}

/// Draggable, semi-transparent floating assistant orb + slide-out control panel for fullscreen video playback.
/// Auto-hides alongside player controls when closed, and stays visible while its slide-out panel is open.
struct FullscreenAssistantOrb: View {
    var controlsVisible: Bool
    @Binding var panelOpen: Bool
    var dubEnabled: Bool
    var onToggleDub: (Bool) -> Void
    var dubLanguage: DubLanguage
    var onSelectLanguage: (DubLanguage) -> Void
    var captionsEnabled: Bool
    var onToggleCaptions: (Bool) -> Void
    var playbackSpeed: Float
    var onSelectSpeed: (Float) -> Void
    var statusText: String = ""
    var onInteract: () -> Void = {}

    @State private var dockedLeading = false
    @State private var verticalFraction: CGFloat = 0.44
    @State private var dragOffset: CGSize = .zero

    private static let speeds: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0]

    private var isShown: Bool { controlsVisible || panelOpen }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let h = max(geo.size.height, 1)
            let clampedY = min(max(h * verticalFraction + dragOffset.height, 60), max(60, h - 76))

            ZStack(alignment: dockedLeading ? .topLeading : .topTrailing) {
                if panelOpen {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.18)) {
                                panelOpen = false
                            }
                            onInteract()
                        }
                }

                HStack(spacing: 10) {
                    if dockedLeading {
                        orbButton(containerWidth: w, containerHeight: h)
                        if panelOpen {
                            slideOutPanel
                                .transition(.move(edge: .leading).combined(with: .opacity))
                        }
                    } else {
                        if panelOpen {
                            slideOutPanel
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                        orbButton(containerWidth: w, containerHeight: h)
                    }
                }
                .padding(.horizontal, 14)
                .offset(x: panelOpen ? 0 : dragOffset.width, y: clampedY - 22)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: dockedLeading ? .topLeading : .topTrailing)
        }
        .opacity(isShown ? 1 : 0)
        .allowsHitTesting(isShown)
        .animation(.easeOut(duration: 0.18), value: isShown)
    }

    private func orbButton(containerWidth: CGFloat, containerHeight: CGFloat) -> some View {
        Button {
            onInteract()
            withAnimation(.easeOut(duration: 0.2)) {
                panelOpen.toggle()
            }
        } label: {
            ZStack {
                Circle()
                    .fill(Theme.deep.opacity(0.82))
                    .overlay(
                        Circle()
                            .strokeBorder(dubEnabled ? Theme.accent : Color.white.opacity(0.42), lineWidth: 1.8)
                    )
                    .shadow(color: .black.opacity(0.5), radius: 8)

                Image(systemName: dubEnabled ? "waveform" : "waveform.slash")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(dubEnabled ? Theme.accent : .white.opacity(0.85))
            }
            .frame(width: 46, height: 46)
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
                .onChanged { val in
                    guard !panelOpen else { return }
                    onInteract()
                    dragOffset = val.translation
                }
                .onEnded { val in
                    guard !panelOpen else { return }
                    let newY = (containerHeight * verticalFraction + val.translation.height) / max(containerHeight, 1)
                    let endX = dockedLeading ? (36 + val.translation.width) : (containerWidth - 36 + val.translation.width)
                    withAnimation(.easeOut(duration: 0.22)) {
                        verticalFraction = min(max(newY, 0.14), 0.84)
                        dockedLeading = endX < containerWidth * 0.5
                        dragOffset = .zero
                    }
                    onInteract()
                }
        )
    }

    private var slideOutPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("VaaniDub", systemImage: "sparkles")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(Theme.accent)
                Spacer()
                Button {
                    onInteract()
                    withAnimation(.easeOut(duration: 0.18)) {
                        panelOpen = false
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
            }

            if !statusText.isEmpty {
                Text(statusText)
                    .font(.caption2)
                    .lineSpacing(2)
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(spacing: 6) {
                panelChip(
                    title: dubEnabled ? "डब चालू ✓" : "डब बंद",
                    active: dubEnabled
                ) {
                    onToggleDub(!dubEnabled)
                }
                panelChip(
                    title: captionsEnabled ? "कैप्शन ✓" : "कैप्शन बंद",
                    active: captionsEnabled
                ) {
                    onToggleCaptions(!captionsEnabled)
                }
            }

            Text("डब की भाषा")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.7))

            HStack(spacing: 5) {
                ForEach(DubLanguage.allCases) { lang in
                    let label = lang == .en ? "EN" : lang.name
                    panelChip(title: label, active: dubLanguage == lang) {
                        if dubLanguage != lang { onSelectLanguage(lang) }
                    }
                }
            }

            Text("स्पीड (Speed)")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.7))

            HStack(spacing: 5) {
                ForEach(Self.speeds, id: \.self) { spd in
                    let label = spd == floor(spd) ? "\(Int(spd))×" : String(format: "%.2g×", spd)
                    panelChip(title: label, active: abs(playbackSpeed - spd) < 0.05) {
                        onSelectSpeed(spd)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 252)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Theme.card.opacity(0.95))
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(Theme.accent.opacity(0.4), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.55), radius: 14, y: 4)
        )
    }

    private func panelChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            onInteract()
            action()
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 38)
                .background(active ? Theme.accent : Theme.elevated, in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(active ? Theme.onAccent : .white)
        }
        .buttonStyle(.plain)
    }
}
