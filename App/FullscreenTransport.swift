import SwiftUI

/// Video clock for the app's own fullscreen controls. Kept separate from the session so the
/// 4×/second time updates only re-render the small control bar, never the whole player/web view.
@MainActor
final class PlayerTransport: ObservableObject {
    @Published var time: Double = 0
    @Published var duration: Double = 0
    @Published var playing: Bool = false
    @Published var isAd: Bool = false
    @Published var qualities: [String] = []

    func update(time t: Double, duration d: Double, playing p: Bool, ad: Bool) {
        // Only publish real changes (a tenth of a second is enough for the seek bar)
        if abs(t - time) >= 0.1 { time = t }
        if d > 0 && abs(d - duration) >= 0.5 { duration = d }
        if p != playing { playing = p }
        if ad != isAd { isAd = ad }
    }
}

enum TransportFormat {
    static func clock(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let total = Int(s.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let sec = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    static func qualityLabel(_ q: String) -> String {
        switch q {
        case "auto": return "ऑटो"
        case "tiny": return "144p"
        case "small": return "240p"
        case "medium": return "360p"
        case "large": return "480p"
        case "hd720": return "720p"
        case "hd1080": return "1080p"
        case "hd1440": return "1440p"
        case "hd2160": return "2160p (4K)"
        default: return q
        }
    }
}

/// YouTube-style player controls for the app's fullscreen: back 10 s, play/pause, forward 10 s,
/// time + seek bar, captions, settings (speed, quality, caption mode) and exit fullscreen.
struct FullscreenTransportControls: View {
    @ObservedObject var transport: PlayerTransport
    var visible: Bool
    var captionsOn: Bool
    var speed: Float
    var captionMode: CaptionDisplayMode
    var onTogglePlay: () -> Void
    var onSeekBy: (Double) -> Void
    var onSeekTo: (Double) -> Void
    var onToggleCaptions: () -> Void
    var onSelectSpeed: (Float) -> Void
    var onSelectCaptionMode: (CaptionDisplayMode) -> Void
    var onSelectQuality: ((String) -> Void)? = nil
    var onLoadQualities: (() -> Void)? = nil
    var onExitFullScreen: () -> Void
    var onInteract: () -> Void

    @State private var scrubbing = false
    @State private var scrubValue: Double = 0

    private static let speeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    var body: some View {
        ZStack {
            if visible {
                // Soft gradients like YouTube so the white controls stay readable on bright video
                VStack(spacing: 0) {
                    Spacer()
                    LinearGradient(colors: [.clear, .black.opacity(0.62)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 130)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)

                centerButtons
                bottomBar
            }
        }
        .animation(.easeOut(duration: 0.18), value: visible)
    }

    private var centerButtons: some View {
        HStack(spacing: 46) {
            roundButton(system: "gobackward.10", size: 26) { onSeekBy(-10) }
                .accessibilityLabel("10 सेकंड पीछे")
            roundButton(system: transport.playing ? "pause.fill" : "play.fill", size: 34) { onTogglePlay() }
                .accessibilityLabel(transport.playing ? "रोकें" : "चलाएँ")
            roundButton(system: "goforward.10", size: 26) { onSeekBy(10) }
                .accessibilityLabel("10 सेकंड आगे")
        }
        .disabled(transport.isAd)
        .opacity(transport.isAd ? 0.35 : 1)
    }

    private func roundButton(system: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button {
            VDHaptics.tap()
            action()
            onInteract()
        } label: {
            Image(systemName: system)
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size * 2.3, height: size * 2.3)
                .background(.black.opacity(0.42), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    private var bottomBar: some View {
        VStack(spacing: 4) {
            Spacer()
            HStack(spacing: 10) {
                Text("\(TransportFormat.clock(scrubbing ? scrubValue : transport.time)) / \(TransportFormat.clock(transport.duration))")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    VDHaptics.tap()
                    onToggleCaptions()
                    onInteract()
                } label: {
                    Image(systemName: captionsOn ? "captions.bubble.fill" : "captions.bubble")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(captionsOn ? Theme.accent : .white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("कैप्शन")

                settingsMenu

                Button {
                    VDHaptics.tap()
                    onExitFullScreen()
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("फ़ुलस्क्रीन बंद करें")
            }
            Slider(
                value: Binding(
                    get: { scrubbing ? scrubValue : min(transport.time, max(transport.duration, 0.1)) },
                    set: { scrubValue = $0 }
                ),
                in: 0...max(transport.duration, 0.1),
                onEditingChanged: { editing in
                    if editing {
                        scrubValue = transport.time
                        scrubbing = true
                    } else {
                        onSeekTo(scrubValue)
                        scrubbing = false
                    }
                    onInteract()
                }
            )
            .tint(.red)
            .disabled(transport.isAd || transport.duration <= 0)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 14)
    }

    private var settingsMenu: some View {
        Menu {
            Section("स्पीड") {
                ForEach(Self.speeds, id: \.self) { s in
                    Button {
                        onSelectSpeed(s)
                        onInteract()
                    } label: {
                        if abs(s - speed) < 0.01 {
                            Label(speedLabel(s), systemImage: "checkmark")
                        } else {
                            Text(speedLabel(s))
                        }
                    }
                }
            }
            Section("कैप्शन") {
                ForEach(CaptionDisplayMode.allCases, id: \.self) { m in
                    Button {
                        onSelectCaptionMode(m)
                        onInteract()
                    } label: {
                        if m == captionMode {
                            Label(m.title, systemImage: "checkmark")
                        } else {
                            Text(m.title)
                        }
                    }
                }
            }
            if let onSelectQuality, !transport.qualities.isEmpty {
                Section("क्वालिटी") {
                    ForEach(transport.qualities, id: \.self) { q in
                        Button {
                            onSelectQuality(q)
                            onInteract()
                        } label: {
                            Text(TransportFormat.qualityLabel(q))
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
.simultaneousGesture(TapGesture().onEnded {
            onLoadQualities?()
            onInteract()
        })
        .accessibilityLabel("सेटिंग")
    }

    private func speedLabel(_ s: Float) -> String {
        abs(s - 1) < 0.01 ? "सामान्य (1×)" : String(format: "%g×", s)
    }
}
