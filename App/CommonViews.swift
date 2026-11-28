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

enum Theme {
    static let accent = Color(red: 0.13, green: 0.78, blue: 0.66)      // peacock teal
    static let deep = Color(red: 0.03, green: 0.13, blue: 0.14)
    static let card = Color(red: 0.06, green: 0.20, blue: 0.21)
    static let gold = Color(red: 0.98, green: 0.78, blue: 0.35)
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
                    Image(systemName: "waveform").foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(line.text).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                        if showSource && !line.source.isEmpty {
                            Text(line.source).font(.footnote).foregroundStyle(.white.opacity(0.6))
                        }
                    }
                    Spacer(minLength: 0)
                    if engine.slowed {
                        Text("धीमा").font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Theme.gold.opacity(0.9), in: Capsule()).foregroundStyle(.black)
                    }
                }
            } else if !status.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().tint(Theme.accent)
                    Text(status).font(.subheadline).foregroundStyle(.white.opacity(0.85))
                }
            } else {
                Text("डब तैयार — वीडियो चलाइए").font(.subheadline).foregroundStyle(.white.opacity(0.6))
            }
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(Theme.gold)
            }
            if let note {
                Text(note).font(.footnote).foregroundStyle(.white.opacity(0.8))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
        .background(Theme.deep)
    }
}

/// Menu to switch the dub language from anywhere.
struct LanguageMenu: View {
    @EnvironmentObject var state: AppState
    var changed: () -> Void = {}

    var body: some View {
        Menu {
            Picker("भाषा", selection: Binding(get: { state.target }, set: { state.target = $0; changed() })) {
                ForEach(DubLanguage.allCases) { l in Text("\(l.name) — \(l.hindiName)").tag(l) }
            }
        } label: {
            Label(state.target.name, systemImage: "globe")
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
            let clampedY = min(max(h * verticalFraction + dragOffset.height, 56), max(56, h - 72))

            ZStack(alignment: dockedLeading ? .topLeading : .topTrailing) {
                if panelOpen {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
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
        .animation(.easeInOut(duration: 0.2), value: isShown)
    }

    private func orbButton(containerWidth: CGFloat, containerHeight: CGFloat) -> some View {
        Button {
            onInteract()
            withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                panelOpen.toggle()
            }
        } label: {
            ZStack {
                Circle()
                    .fill(Theme.deep.opacity(0.72))
                    .overlay(
                        Circle()
                            .strokeBorder(dubEnabled ? Theme.accent : Color.white.opacity(0.45), lineWidth: 1.8)
                    )
                    .shadow(color: dubEnabled ? Theme.accent.opacity(0.45) : .black.opacity(0.45), radius: 8)

                Image(systemName: dubEnabled ? "waveform" : "waveform.slash")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(dubEnabled ? Theme.accent : .white.opacity(0.85))
            }
            .frame(width: 44, height: 44)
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
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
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
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                        panelOpen = false
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                }
                .buttonStyle(.plain)
            }

            if !statusText.isEmpty {
                Text(statusText)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 7))
            }

            // 1. Dub On/Off + Captions On/Off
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

            // 2. Dub Language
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

            // 3. Playback Speed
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
        .frame(width: 244)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Theme.deep.opacity(0.92))
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(Theme.accent.opacity(0.45), lineWidth: 1)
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
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.vertical, 6)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity)
                .background(active ? Theme.accent : Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(active ? Color(red: 0.01, green: 0.14, blue: 0.13) : .white)
        }
        .buttonStyle(.plain)
    }
}
