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

/// The owner's concept palette: deep navy, frosted glass, electric blue with a cyan glow.
enum Theme {
    static let accent = Color(red: 0.184, green: 0.420, blue: 1.0)      // electric blue (#2F6BFF)
    static let accentDeep = Color(red: 0.094, green: 0.220, blue: 0.816) // gradient end (#1838D0)
    static let cyan = Color(red: 0.247, green: 0.827, blue: 1.0)        // sound / live accents (#3FD3FF)
    static let green = Color(red: 0.212, green: 0.847, blue: 0.424)     // on-device status dot (#36D86C)
    static let onAccent = Color.white
    static let deep = Color(red: 0.039, green: 0.059, blue: 0.118)      // navy base (#0A0F1E)
    static let card = Color(red: 0.075, green: 0.102, blue: 0.196)      // glass-on-navy surface (#131A32)
    static let elevated = Color(red: 0.110, green: 0.145, blue: 0.267)  // chips / controls (#1C2544)
    static let border = Color(red: 0.663, green: 0.737, blue: 0.910).opacity(0.18)
    static let rim = Color(red: 0.663, green: 0.737, blue: 0.910).opacity(0.22)
    static let text = Color(red: 0.918, green: 0.941, blue: 1.0)        // #EAF0FF
    static let textSecondary = Color(red: 0.639, green: 0.682, blue: 0.804) // #A3AECD
    static let textTertiary = Color(red: 0.431, green: 0.478, blue: 0.627)  // #6E7AA0
    static let gold = Color(red: 0.96, green: 0.75, blue: 0.32)         // reserved for warning/error alerts

    static let primaryGradient = LinearGradient(colors: [Color(red: 0.247, green: 0.478, blue: 1.0), accentDeep],
                                                startPoint: .topLeading, endPoint: .bottomTrailing)
    static let background = LinearGradient(colors: [Color(red: 0.051, green: 0.078, blue: 0.157), deep,
                                                    Color(red: 0.024, green: 0.035, blue: 0.078)],
                                           startPoint: .top, endPoint: .bottom)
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

/// Small source badge showing which subtitle pipeline is active (e.g. "स्रोत: स्क्रीन").
struct SourceBadgeView: View {
    var activeSource: ActiveSubtitleSource

    private var iconName: String {
        switch activeSource {
        case .screenOCR: return "text.viewfinder"
        case .textSubtitles, .youtubeCC: return "captions.bubble.fill"
        case .whisper: return "waveform"
        case .none: return "sparkles"
        }
    }

    var body: some View {
        if activeSource != .none {
            HStack(spacing: 4) {
                Image(systemName: iconName)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.accent)
                Text(activeSource.badgeText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.black.opacity(0.64), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.35), lineWidth: 0.8))
        }
    }
}

/// Hint pill shown when both Source 1 (text/YT subs) and Source 2 (on-screen OCR) exist.
struct ScreenSubtitlesHintPill: View {
    var onSwitch: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onSwitch) {
                HStack(spacing: 5) {
                    Image(systemName: "text.viewfinder")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.accent)
                    Text("स्क्रीन पर भी सबटाइटल मिले — बदलें?")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(.vertical, 6)
                .padding(.leading, 10)
                .padding(.trailing, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss hint")
        }
        .background(Theme.card.opacity(0.94), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.65), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
    }
}

/// Isolated live caption observer so caption updates never invalidate the parent player or orb tree.
struct LiveCaptionOverlay: View {
    @ObservedObject var engine: DubEngine
    let mode: CaptionDisplayMode
    let dubEnabled: Bool
    var bottomPadding: CGFloat = 26

    var body: some View {
        CaptionOverlayView(
            line: engine.current,
            mode: mode,
            dubEnabled: dubEnabled,
            bottomPadding: bottomPadding
        )
    }
}

/// Fullscreen & overlay caption banner supporting अनुवाद / मूल / दोनों / बंद and SDH tag-only lines.
struct CaptionOverlayView: View {
    let line: DubLine?
    let mode: CaptionDisplayMode
    let dubEnabled: Bool
    var bottomPadding: CGFloat = 26

    var body: some View {
        if mode != .off, dubEnabled, let line {
            let primary = primaryText(for: line)
            let secondary = secondaryText(for: line)
            if !primary.isEmpty || !secondary.isEmpty {
                VStack {
                    Spacer()
                    VStack(spacing: 3) {
                        if !primary.isEmpty {
                            Text(primary)
                                .font(.system(size: line.speakable ? 17.5 : 15, weight: line.speakable ? .semibold : .medium))
                                .italic(!line.speakable)
                                .lineSpacing(4)
                                .foregroundStyle(line.speakable ? .white : .white.opacity(0.84))
                                .multilineTextAlignment(.center)
                        }
                        if !secondary.isEmpty {
                            Text(secondary)
                                .font(.system(size: 13.5, weight: .regular))
                                .lineSpacing(2)
                                .foregroundStyle(.white.opacity(0.76))
                                .multilineTextAlignment(.center)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 16)
                    .padding(.bottom, bottomPadding)
                }
                .allowsHitTesting(false)
            }
        }
    }

    private func primaryText(for line: DubLine) -> String {
        switch mode {
        case .off: return ""
        case .translated, .both: return line.text
        case .original: return line.source.isEmpty ? line.text : line.source
        }
    }

    private func secondaryText(for line: DubLine) -> String {
        guard mode == .both, !line.source.isEmpty, line.source != line.text else { return "" }
        return line.source
    }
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
                    .fill(engine.isSpeakingNow ? Theme.accent : Theme.accent.opacity(0.68))
                    .frame(width: 7, height: 7)
                Text(engine.isSpeakingNow ? "\(targetLanguage.hindiName) डब · बोल रहा है" : "\(targetLanguage.hindiName) डब")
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

/// The strip under the video: the line being spoken (or SDH tag), source badge, plus status / warnings.
struct DubStrip: View {
    @ObservedObject var engine: DubEngine
    var status: String
    var warning: String?
    var note: String? = nil
    var showSource = false
    var captionMode: CaptionDisplayMode = .translated
    var activeSource: ActiveSubtitleSource = .none

    private var effectiveMode: CaptionDisplayMode {
        if showSource && captionMode == .translated { return .both }
        return captionMode
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let line = engine.current, effectiveMode != .off {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: line.speakable ? "waveform" : "music.note")
                        .foregroundStyle(line.speakable ? Theme.accent : .white.opacity(0.65))
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 3) {
                        if effectiveMode == .original {
                            Text(line.source.isEmpty ? line.text : line.source)
                                .font(.system(size: 17, weight: .semibold))
                                .italic(!line.speakable)
                                .lineSpacing(4)
                                .foregroundStyle(.white)
                        } else {
                            Text(line.text)
                                .font(.system(size: 17.5, weight: .semibold))
                                .italic(!line.speakable)
                                .lineSpacing(4)
                                .foregroundStyle(line.speakable ? .white : .white.opacity(0.82))
                            if effectiveMode == .both && !line.source.isEmpty && line.source != line.text {
                                Text(line.source)
                                    .font(.footnote)
                                    .lineSpacing(2)
                                    .foregroundStyle(.white.opacity(0.62))
                            }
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
                    } else if activeSource != .none {
                        SourceBadgeView(activeSource: activeSource)
                    }
                }
            } else if !status.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().tint(Theme.accent)
                    Text(status)
                        .font(.subheadline)
                        .lineSpacing(3)
                        .foregroundStyle(.white.opacity(0.88))
                    Spacer(minLength: 0)
                    if activeSource != .none {
                        SourceBadgeView(activeSource: activeSource)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Text("डब तैयार — वीडियो चलाइए")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.62))
                    Spacer(minLength: 0)
                    if activeSource != .none {
                        SourceBadgeView(activeSource: activeSource)
                    }
                }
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

/// Compact inline source/track/OCR bar for player screens (used on Web, YouTube, or inline bars).
struct InlineSubtitleSourceBar: View {
    var sourceChoice: SubtitleSourceChoice
    var activeSource: ActiveSubtitleSource
    var availableTracks: [SubtitleTrackOption]
    var selectedTrackID: String?
    var ocrLanguage: OCRLanguageOption
    var supportsWhisper: Bool = true
    var showScreenHint: Bool = false
    var onSelectSource: (SubtitleSourceChoice) -> Void
    var onSelectTrack: (String) -> Void
    var onSelectOCRLanguage: (OCRLanguageOption) -> Void
    var onSwitchToScreen: () -> Void
    var onDismissHint: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showScreenHint {
                ScreenSubtitlesHintPill(onSwitch: onSwitchToScreen, onDismiss: onDismissHint)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if activeSource != .none {
                        SourceBadgeView(activeSource: activeSource)
                    }

                    Menu {
                        ForEach(SubtitleSourceChoice.allCases) { opt in
                            Button {
                                onSelectSource(opt)
                            } label: {
                                HStack {
                                    Text(opt.title)
                                    if sourceChoice == opt {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                            .disabled(!supportsWhisper && opt == .whisper)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "captions.bubble")
                                .font(.caption.weight(.bold))
                            Text("स्रोत: \(sourceChoice.shortTitle)")
                                .font(.caption.weight(.semibold))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 34)
                        .background(Theme.elevated, in: Capsule())
                    }

                    if availableTracks.count > 1 {
                        Menu {
                            ForEach(availableTracks) { tr in
                                Button {
                                    onSelectTrack(tr.id)
                                } label: {
                                    HStack {
                                        Text(tr.title)
                                        if selectedTrackID == tr.id {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "list.bullet")
                                    .font(.caption2.weight(.bold))
                                Text(currentTrackTitle)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 34)
                            .background(Theme.elevated, in: Capsule())
                        }
                    }

                    if sourceChoice == .screenOCR || activeSource == .screenOCR || sourceChoice == .auto {
                        Menu {
                            ForEach(OCRLanguageOption.allCases) { lang in
                                Button {
                                    onSelectOCRLanguage(lang)
                                } label: {
                                    HStack {
                                        Text(lang.title)
                                        if ocrLanguage == lang {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "text.viewfinder")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Theme.accent)
                                Text("OCR: \(ocrLanguage.shortTitle)")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 34)
                            .background(Theme.elevated, in: Capsule())
                        }
                    }
                }
                .padding(.horizontal, 12)
            }
        }
        .padding(.vertical, 6)
        .background(Theme.deep)
    }

    private var currentTrackTitle: String {
        if let id = selectedTrackID, let tr = availableTracks.first(where: { $0.id == id }) {
            return tr.title
        }
        return "ट्रैक (\(availableTracks.count))"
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

/// Haptic feedback helper for orb controls & toggles.
@MainActor
enum VDHaptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let selection = UISelectionFeedbackGenerator()

    static func tap() { light.impactOccurred() }
    static func snap() { medium.impactOccurred() }
    static func select() { selection.selectionChanged() }
}

/// Draggable, semi-transparent floating assistant orb + full-featured scrollable control panel for
/// fullscreen playback across Local, Universal (VLC), Web, and YouTube players.
/// Fits cleanly within any portrait or landscape screen height with a sticky header and its own ScrollView.
struct FullscreenAssistantOrb: View {
    @EnvironmentObject var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var controlsVisible: Bool
    @Binding var panelOpen: Bool

    // Subtitle source & track
    var sourceChoice: SubtitleSourceChoice
    var activeSource: ActiveSubtitleSource
    var availableTracks: [SubtitleTrackOption]
    var selectedTrackID: String?
    var supportsWhisper: Bool = true
    var showScreenHint: Bool = false
    var onSelectSource: (SubtitleSourceChoice) -> Void
    var onSelectTrack: (String) -> Void
    var onDismissScreenHint: () -> Void = {}

    // OCR language
    var onSelectOCRLanguage: (OCRLanguageOption) -> Void

    // Dub on/off, dub language, voice
    var dubEnabled: Bool
    var onToggleDub: (Bool) -> Void
    var dubLanguage: DubLanguage
    var onSelectLanguage: (DubLanguage) -> Void
    var onSelectVoice: (String) -> Void

    // Caption mode (अनुवाद / मूल / दोनों / बंद)
    var captionMode: CaptionDisplayMode
    var onSelectCaptionMode: (CaptionDisplayMode) -> Void

    // Original volume & dub timing offset (±1 s)
    var origVolume: Double
    var onChangeOrigVolume: (Double) -> Void
    var dubOffset: Double
    var onChangeDubOffset: (Double) -> Void

    // Speed
    var playbackSpeed: Float
    var onSelectSpeed: (Float) -> Void

    // Status & quick navigation
    var statusText: String = ""
    var onCloseFullScreen: () -> Void
    var onQuickDownload: (() -> Void)? = nil
    var onInteract: () -> Void = {}

    @State private var dockedLeading = false
    @State private var verticalFraction: CGFloat = 0.44
    // Live drag translation lives in @GestureState: it updates only this small view (no parent
    // re-render per finger move) and springs back together with the snap when the finger lifts.
    @GestureState(resetTransaction: Transaction(animation: .interactiveSpring(response: 0.32, dampingFraction: 0.86)))
    private var dragOffset: CGSize = .zero
    @State private var isDragging = false
    @State private var cachedVoices: [AVSpeechSynthesisVoice] = []
    @State private var cachedVoicesLang: DubLanguage?

    private static let speeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    private var isShown: Bool { controlsVisible || panelOpen }

    private var panelSpring: Animation {
        reduceMotion
            ? .easeOut(duration: 0.14)
            : .interactiveSpring(response: 0.35, dampingFraction: 0.85, blendDuration: 0.12)
    }

    private var snapSpring: Animation {
        reduceMotion
            ? .easeOut(duration: 0.14)
            : .interactiveSpring(response: 0.35, dampingFraction: 0.85)
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let h = max(geo.size.height, 1)
            let safeTop = geo.safeAreaInsets.top
            let safeBottom = geo.safeAreaInsets.bottom
            let safeLeading = geo.safeAreaInsets.leading
            let safeTrailing = geo.safeAreaInsets.trailing
            let minY = max(56, safeTop + 48)
            let maxY = max(minY, h - max(68, safeBottom + 60))
            let clampedY = min(max(h * verticalFraction + dragOffset.height, minY), maxY)

            let availW = max(248, w - safeLeading - safeTrailing - 24)
            let availH = max(200, h - safeTop - safeBottom - 20)
            let panelWidth = min(344, availW)
            let panelMaxHeight = min(620, availH)

            ZStack {
                if panelOpen {
                    Color.black.opacity(0.38)
                        .ignoresSafeArea()
                        .transition(.opacity)
                        .onTapGesture {
                            VDHaptics.tap()
                            withAnimation(panelSpring) {
                                panelOpen = false
                            }
                            onInteract()
                        }

                    HStack(spacing: 0) {
                        if !dockedLeading { Spacer(minLength: 0) }
                        fullPanel(width: panelWidth, maxHeight: panelMaxHeight)
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .move(edge: dockedLeading ? .leading : .trailing)
                                        .combined(with: .opacity)
                                        .combined(with: .scale(scale: 0.96, anchor: dockedLeading ? .leading : .trailing))
                            )
                        if dockedLeading { Spacer(minLength: 0) }
                    }
                    .padding(.leading, max(12, safeLeading + 8))
                    .padding(.trailing, max(12, safeTrailing + 8))
                    .padding(.top, max(10, safeTop + 6))
                    .padding(.bottom, max(10, safeBottom + 6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    ZStack(alignment: dockedLeading ? .topLeading : .topTrailing) {
                        orbButton(containerWidth: w, containerHeight: h, minY: minY, maxY: maxY)
                            .padding(.leading, dockedLeading ? max(14, safeLeading + 10) : 0)
                            .padding(.trailing, dockedLeading ? 0 : max(14, safeTrailing + 10))
                            .offset(x: dragOffset.width, y: clampedY - 26)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: dockedLeading ? .topLeading : .topTrailing)
                    .transition(.opacity)
                }
            }
            .animation(panelSpring, value: panelOpen)
            .onChange(of: geo.size) { _, _ in
                // Keep the orb on-screen after rotation (the drag offset resets by itself).
                isDragging = false
                verticalFraction = min(max(verticalFraction, 0.16), 0.82)
            }
        }
        .opacity(isShown ? 1 : 0)
        .allowsHitTesting(isShown)
        .animation(reduceMotion ? .linear(duration: 0.1) : .easeOut(duration: 0.18), value: isShown)
        .onAppear { refreshVoiceCacheIfNeeded() }
        .onChange(of: dubLanguage) { _, _ in refreshVoiceCacheIfNeeded() }
    }

    private func refreshVoiceCacheIfNeeded() {
        guard cachedVoicesLang != dubLanguage else { return }
        cachedVoicesLang = dubLanguage
        let lang = dubLanguage
        Task { @MainActor in
            let list = await Task.detached(priority: .utility) {
                VoiceCatalog.voices(for: lang)
            }.value
            if cachedVoicesLang == lang {
                cachedVoices = list
            }
        }
    }

    private func orbButton(containerWidth: CGFloat, containerHeight: CGFloat, minY: CGFloat, maxY: CGFloat) -> some View {
        let drag = DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .updating($dragOffset) { value, state, transaction in
                // No implicit animation while the finger moves: the orb follows it 1:1 at display rate.
                transaction.animation = nil
                state = value.translation
            }
            .onChanged { _ in
                guard !panelOpen, !isDragging else { return }
                isDragging = true          // set once per drag, not on every move
                onInteract()
            }
            .onEnded { val in
                guard !panelOpen else { return }
                // Velocity-aware edge snapping using predictedEndTranslation
                let pred = val.predictedEndTranslation
                let curStartX: CGFloat = dockedLeading ? 40 : (containerWidth - 40)
                let predictedX = curStartX + pred.width
                let predictedY = min(max(containerHeight * verticalFraction + pred.height * 0.65, minY), maxY)
                let nextFrac = predictedY / max(containerHeight, 1)
                let nextLeading = predictedX < containerWidth * 0.5

                VDHaptics.snap()
                withAnimation(snapSpring) {
                    verticalFraction = min(max(nextFrac, 0.16), 0.82)
                    dockedLeading = nextLeading
                    isDragging = false
                }
                onInteract()
            }

        return ZStack {
            Circle()
                .fill(Theme.deep.opacity(0.88))
                .overlay(
                    Circle()
                        .strokeBorder(dubEnabled ? Theme.accent : Color.white.opacity(0.45), lineWidth: 2.0)
                )
                .shadow(color: dubEnabled ? Theme.accent.opacity(0.32) : .black.opacity(0.5), radius: isDragging ? 12 : 8)

            Image(systemName: dubEnabled ? "waveform" : "waveform.slash")
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(dubEnabled ? Theme.accent : .white.opacity(0.85))
        }
        .frame(width: 52, height: 52)
        .compositingGroup()
        .scaleEffect(isDragging && !reduceMotion ? 1.08 : 1.0)
        .animation(reduceMotion ? nil : .interactiveSpring(response: 0.25, dampingFraction: 0.8), value: isDragging)
        .contentShape(Circle().inset(by: -8))
        .onTapGesture {
            guard !isDragging else { return }
            VDHaptics.tap()
            onInteract()
            withAnimation(panelSpring) {
                panelOpen = true
            }
        }
        .gesture(drag)
        .accessibilityElement()
        .accessibilityLabel("VaaniDub नियंत्रण पैनल")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            withAnimation(panelSpring) { panelOpen = true }
        }
    }

    private func fullPanel(width: CGFloat, maxHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            // Sticky Header (always visible while body scrolls smoothly at 60 fps)
            HStack(spacing: 8) {
                Label("VaaniDub", systemImage: "sparkles")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.accent)

                if activeSource != .none {
                    SourceBadgeView(activeSource: activeSource)
                }

                Spacer(minLength: 4)

                Button {
                    VDHaptics.tap()
                    onInteract()
                    withAnimation(panelSpring) {
                        panelOpen = false
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.82))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close panel")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Theme.deep.opacity(0.98))

            Divider().background(Theme.border)

            // Smooth 60 fps Scrollable Body containing ALL app controls
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    statusAndHintSection
                    dubControlSection
                    subtitleSourceSection
                    ocrLanguageSection
                    dubLanguageSection
                    voiceSection
                    captionModeSection
                    volumeSection
                    offsetSection
                    speedSection
                    quickActionsSection
                }
                .padding(14)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: width)
        .frame(maxHeight: maxHeight)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.card.opacity(0.97))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Theme.accent.opacity(0.45), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.6), radius: 16, y: 4)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private var statusAndHintSection: some View {
        if !statusText.isEmpty {
            Text(statusText)
                .font(.caption)
                .lineSpacing(2)
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 9))
        }

        if showScreenHint {
            ScreenSubtitlesHintPill(
                onSwitch: {
                    onInteract()
                    onSelectSource(.screenOCR)
                },
                onDismiss: {
                    onInteract()
                    onDismissScreenHint()
                }
            )
        }
    }

    private var dubControlSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("डब नियंत्रण")
            HStack(spacing: 8) {
                panelChip(title: dubEnabled ? "डब चालू ✓" : "डब चालू करें", active: dubEnabled) {
                    onToggleDub(true)
                }
                panelChip(title: !dubEnabled ? "डब बंद ✓" : "डब बंद करें", active: !dubEnabled) {
                    onToggleDub(false)
                }
            }
        }
    }

    private var subtitleSourceSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("सबटाइटल स्रोत")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(SubtitleSourceChoice.allCases) { opt in
                    let disabled = !supportsWhisper && opt == .whisper
                    panelChip(
                        title: opt.title,
                        active: sourceChoice == opt,
                        disabled: disabled
                    ) {
                        onSelectSource(opt)
                    }
                }
            }

            if availableTracks.count > 1 {
                Menu {
                    ForEach(availableTracks) { tr in
                        Button {
                            onInteract()
                            onSelectTrack(tr.id)
                        } label: {
                            HStack {
                                Text(tr.title)
                                if selectedTrackID == tr.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    pickerRowLabel(title: "सबटाइटल ट्रैक", value: selectedTrackName)
                }
            }
        }
    }

    private var ocrLanguageSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("OCR भाषा (स्क्रीन टेक्स्ट)")
            Menu {
                ForEach(OCRLanguageOption.allCases) { lang in
                    Button {
                        onInteract()
                        onSelectOCRLanguage(lang)
                    } label: {
                        HStack {
                            Text(lang.title)
                            if state.ocrLanguage == lang {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                pickerRowLabel(title: "OCR भाषा", value: state.ocrLanguage.title)
            }
        }
    }

    private var dubLanguageSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("डब की भाषा")
            HStack(spacing: 6) {
                ForEach(DubLanguage.allCases) { lang in
                    let label = lang == .en ? "EN" : lang.name
                    panelChip(title: label, active: dubLanguage == lang) {
                        if dubLanguage != lang { onSelectLanguage(lang) }
                    }
                }
            }
        }
    }

    private var voiceSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("आवाज़ (Voice)")
            let voices = cachedVoices
            let packs = VoiceLibrary.hasVoices(for: dubLanguage) ? VoiceLibrary.allUsablePacks : []
            let currentVoiceID = state.voiceIDs[dubLanguage.rawValue] ?? ""

            Menu {
                Button {
                    onInteract()
                    onSelectVoice("")
                } label: {
                    HStack {
                        Text(defaultVoiceLabel)
                        if currentVoiceID.isEmpty { Image(systemName: "checkmark") }
                    }
                }
                ForEach(packs, id: \.name) { p in
                    ForEach(p.speakers) { sp in
                        Button {
                            onInteract()
                            onSelectVoice(sp.id)
                        } label: {
                            HStack {
                                Text(sp.name)
                                if currentVoiceID == sp.id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
                ForEach(voices, id: \.identifier) { v in
                    Button {
                        onInteract()
                        onSelectVoice(v.identifier)
                    } label: {
                        HStack {
                            Text("iPhone · \(v.name) · \(VoiceCatalog.qualityName(v))")
                            if currentVoiceID == v.identifier { Image(systemName: "checkmark") }
                        }
                    }
                }
            } label: {
                pickerRowLabel(title: "आवाज़", value: currentVoiceName(id: currentVoiceID, packs: packs, voices: voices))
            }
        }
    }

    private var captionModeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("कैप्शन मोड")
            HStack(spacing: 6) {
                ForEach(CaptionDisplayMode.allCases) { mode in
                    panelChip(title: mode.title, active: captionMode == mode) {
                        onSelectCaptionMode(mode)
                    }
                }
            }
        }
    }

    private var volumeSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                sectionHeader("मूल आवाज़ (Original Volume)")
                Spacer()
                Text("\(Int((origVolume * 100).rounded()))%")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Theme.accent)
            }
            Slider(
                value: Binding(
                    get: { origVolume },
                    set: {
                        onInteract()
                        onChangeOrigVolume($0)
                    }
                ),
                in: 0...1
            )
            .tint(Theme.accent)
        }
    }

    private var offsetSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionHeader("डब समय अंतर (±1 s)")
                Spacer()
                Text(String(format: "%+.1fs", dubOffset))
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(abs(dubOffset) > 0.01 ? Theme.accent : .white.opacity(0.8))
            }
            HStack(spacing: 6) {
                panelChip(title: "−0.1s", active: false) {
                    onChangeDubOffset(max(-1.0, ((dubOffset - 0.1) * 10.0).rounded() / 10.0))
                }
                panelChip(title: "0.0s", active: abs(dubOffset) < 0.01) {
                    onChangeDubOffset(0.0)
                }
                panelChip(title: "+0.1s", active: false) {
                    onChangeDubOffset(min(1.0, ((dubOffset + 0.1) * 10.0).rounded() / 10.0))
                }
            }
            Slider(
                value: Binding(
                    get: { dubOffset },
                    set: {
                        onInteract()
                        onChangeDubOffset(($0 * 10.0).rounded() / 10.0)
                    }
                ),
                in: -1.0...1.0,
                step: 0.1
            )
            .tint(Theme.accent)
        }
    }

    private var speedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("स्पीड (Speed)")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 54), spacing: 6)], spacing: 6) {
                ForEach(Self.speeds, id: \.self) { spd in
                    let label = spd == floor(spd) ? "\(Int(spd))×" : String(format: "%.2g×", spd)
                    panelChip(title: label, active: abs(playbackSpeed - spd) < 0.04) {
                        onSelectSpeed(spd)
                    }
                }
            }
        }
    }

    private var quickActionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("त्वरित विकल्प (Quick Actions)")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                quickActionChip(title: "फाइल खोलें", icon: "folder.badge.plus") {
                    runQuickNavigation {
                        state.path.removeAll()
                        state.selectedTab = .home
                        state.pendingOpenFilePicker = true
                    }
                }
                quickActionChip(title: "मेरी वीडियो", icon: "film.stack") {
                    runQuickNavigation {
                        state.path.removeAll()
                        state.selectedTab = .videos
                    }
                }
                quickActionChip(title: "डाउनलोड", icon: "arrow.down.circle") {
                    if let onQuickDownload {
                        panelOpen = false
                        onQuickDownload()
                    } else {
                        runQuickNavigation {
                            state.path.removeAll()
                            state.selectedTab = .videos
                            state.pendingDownloadPrompt = true
                        }
                    }
                }
                quickActionChip(title: "वेब", icon: "globe") {
                    runQuickNavigation {
                        state.path.removeAll()
                        state.selectedTab = .web
                    }
                }
                quickActionChip(title: "होम", icon: "house.fill") {
                    runQuickNavigation {
                        state.path.removeAll()
                        state.selectedTab = .home
                    }
                }
            }
        }
    }

    private func runQuickNavigation(_ action: @escaping @MainActor () -> Void) {
        onInteract()
        panelOpen = false
        onCloseFullScreen()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 220_000_000)
            action()
        }
    }

    private var selectedTrackName: String {
        if let id = selectedTrackID, let tr = availableTracks.first(where: { $0.id == id }) {
            return tr.title
        }
        return availableTracks.first?.title ?? "ऑटो"
    }

    private var defaultVoiceLabel: String {
        if let v = VoiceLibrary.defaultVoice(for: dubLanguage) {
            let speakerName = v.0.speakers.first(where: { $0.sid == v.1 })?.name
                ?? v.0.speakers.first?.name
                ?? v.0.name
            return "अपने आप (\(speakerName))"
        }
        return "अपने आप (सबसे अच्छी)"
    }

    private func currentVoiceName(id: String, packs: [VoicePack], voices: [AVSpeechSynthesisVoice]) -> String {
        if id.isEmpty { return defaultVoiceLabel }
        for p in packs {
            if let sp = p.speakers.first(where: { $0.id == id }) { return sp.name }
        }
        if let v = voices.first(where: { $0.identifier == id }) { return "iPhone · \(v.name)" }
        return defaultVoiceLabel
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white.opacity(0.72))
    }

    private func pickerRowLabel(title: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.75))
            Spacer(minLength: 4)
            Text(value)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(0.55))
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 10))
    }

    private func panelChip(title: String, active: Bool, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            guard !disabled else { return }
            VDHaptics.select()
            onInteract()
            action()
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(active ? Theme.accent : Theme.elevated, in: RoundedRectangle(cornerRadius: 9))
                .foregroundStyle(disabled ? .white.opacity(0.32) : (active ? Theme.onAccent : .white))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func quickActionChip(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            VDHaptics.tap()
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Theme.accent)
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}
