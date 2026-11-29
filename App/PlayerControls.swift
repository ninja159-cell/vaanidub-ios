import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

// MARK: - Picture-in-Picture Bridge (for AVPlayerLayer)

@MainActor
final class PiPBridge: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    @Published private(set) var isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    @Published private(set) var isPossible = false
    @Published private(set) var isActive = false
    var onStateChange: ((Bool, Bool) -> Void)?

    private var controller: AVPictureInPictureController?
    private weak var attachedLayer: AVPlayerLayer?
    private var possibleObservation: NSKeyValueObservation?
    private var activeObservation: NSKeyValueObservation?

    func attach(to layer: AVPlayerLayer) {
        guard isSupported else { return }
        if attachedLayer === layer, controller != nil { return }
        // Keep existing active PiP session untouched while switching inline <-> fullscreen
        if isActive { return }

        possibleObservation?.invalidate()
        activeObservation?.invalidate()
        attachedLayer = layer

        guard let pip = AVPictureInPictureController(playerLayer: layer) else {
            controller = nil
            isPossible = false
            onStateChange?(false, isActive)
            return
        }
        pip.delegate = self
        pip.canStartPictureInPictureAutomaticallyFromInline = true
        controller = pip
        isPossible = pip.isPictureInPicturePossible
        isActive = pip.isPictureInPictureActive
        onStateChange?(isPossible, isActive)

        possibleObservation = pip.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] ctrl, _ in
            let flag = ctrl.isPictureInPicturePossible
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPossible = flag
                self.onStateChange?(self.isPossible, self.isActive)
            }
        }
        activeObservation = pip.observe(\.isPictureInPictureActive, options: [.new]) { [weak self] ctrl, _ in
            let flag = ctrl.isPictureInPictureActive
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isActive = flag
                self.onStateChange?(self.isPossible, self.isActive)
            }
        }
    }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        }
    }

    func stop() {
        if controller?.isPictureInPictureActive == true {
            controller?.stopPictureInPicture()
        }
        possibleObservation?.invalidate()
        activeObservation?.invalidate()
        possibleObservation = nil
        activeObservation = nil
        controller = nil
        attachedLayer = nil
        isPossible = false
        isActive = false
    }
}

// MARK: - Player Gesture HUD Feedback Model

enum PlayerGestureHUD: Equatable {
    case skipBackward(Int)
    case skipForward(Int)
    case brightness(Double)
    case volume(Double)
    case fitMode(Bool)      // true = Fill, false = Fit
    case lockState(Bool)    // true = Locked, false = Unlocked
}

// MARK: - UIKit Multi-Gesture Surface (Double-Tap ±10s, Vertical Brightness/Volume, Pinch Fit/Fill)

struct PlayerGestureSurface: UIViewRepresentable {
    var isLocked: Bool
    var onSingleTap: () -> Void
    var onSkip: (Double) -> Void
    var onTogglePlay: () -> Void
    var onSetZoomFill: (Bool) -> Void
    var onHUD: (PlayerGestureHUD) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> GestureHostView {
        let view = GestureHostView()
        view.backgroundColor = .clear
        context.coordinator.install(on: view)
        return view
    }

    func updateUIView(_ uiView: GestureHostView, context: Context) {
        context.coordinator.parent = self
    }

    final class GestureHostView: UIView {
        let volumeView: MPVolumeView = {
            let mv = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 10, height: 10))
            mv.alpha = 0.0001
            mv.isUserInteractionEnabled = false
            return mv
        }()

        override init(frame: CGRect) {
            super.init(frame: frame)
            addSubview(volumeView)
        }

        required init?(coder: NSCoder) { fatalError() }

        var volumeSlider: UISlider? {
            volumeView.subviews.compactMap { $0 as? UISlider }.first
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PlayerGestureSurface
        private var panIsLeftSide = true
        private var startValue: CGFloat = 0.5
        private var pinchTriggered = false

        init(parent: PlayerGestureSurface) {
            self.parent = parent
        }

        func install(on view: GestureHostView) {
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
            doubleTap.numberOfTapsRequired = 2
            doubleTap.delegate = self

            let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
            singleTap.numberOfTapsRequired = 1
            singleTap.require(toFail: doubleTap)
            singleTap.delegate = self

            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self

            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
            pinch.delegate = self

            view.addGestureRecognizer(doubleTap)
            view.addGestureRecognizer(singleTap)
            view.addGestureRecognizer(pan)
            view.addGestureRecognizer(pinch)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let v = gestureRecognizer.view else { return false }
            if let pan = gestureRecognizer as? UIPanGestureRecognizer {
                if parent.isLocked { return false }
                let loc = pan.location(in: v)
                // Leave top/bottom edges free for iOS Control Center / Home Indicator
                if loc.y < 30 || loc.y > v.bounds.height - 30 { return false }
                let vel = pan.velocity(in: v)
                return abs(vel.y) > abs(vel.x) * 1.15
            }
            if gestureRecognizer is UIPinchGestureRecognizer {
                return !parent.isLocked
            }
            return true
        }

        @objc private func handleSingleTap(_ gr: UITapGestureRecognizer) {
            guard gr.state == .ended else { return }
            parent.onSingleTap()
        }

        @objc private func handleDoubleTap(_ gr: UITapGestureRecognizer) {
            guard gr.state == .ended, let v = gr.view else { return }
            if parent.isLocked {
                parent.onSingleTap()
                return
            }
            let x = gr.location(in: v).x
            let w = max(v.bounds.width, 1)
            if x < w * 0.42 {
                parent.onSkip(-10)
                parent.onHUD(.skipBackward(10))
            } else if x > w * 0.58 {
                parent.onSkip(10)
                parent.onHUD(.skipForward(10))
            } else {
                parent.onTogglePlay()
            }
        }

        @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
            guard !parent.isLocked, let v = gr.view as? GestureHostView else { return }
            let h = max(v.bounds.height * 0.72, 140)
            let screen = v.window?.windowScene?.screen ?? UIScreen.main

            switch gr.state {
            case .began:
                let x = gr.location(in: v).x
                panIsLeftSide = x < v.bounds.width * 0.5
                if panIsLeftSide {
                    startValue = screen.brightness
                } else {
                    let curVol = v.volumeSlider?.value ?? AVAudioSession.sharedInstance().outputVolume
                    startValue = CGFloat(curVol)
                }
            case .changed:
                let dy = gr.translation(in: v).y
                let next = min(1.0, max(0.0, startValue - (dy / h)))
                if panIsLeftSide {
                    screen.brightness = max(0.02, next)
                    parent.onHUD(.brightness(Double(next)))
                } else {
                    v.volumeSlider?.setValue(Float(next), animated: false)
                    v.volumeSlider?.sendActions(for: .touchUpInside)
                    parent.onHUD(.volume(Double(next)))
                }
            default:
                break
            }
        }

        @objc private func handlePinch(_ gr: UIPinchGestureRecognizer) {
            guard !parent.isLocked else { return }
            switch gr.state {
            case .began:
                pinchTriggered = false
            case .changed:
                guard !pinchTriggered else { return }
                if gr.scale > 1.12 {
                    pinchTriggered = true
                    parent.onSetZoomFill(true)
                    parent.onHUD(.fitMode(true))
                } else if gr.scale < 0.88 {
                    pinchTriggered = true
                    parent.onSetZoomFill(false)
                    parent.onHUD(.fitMode(false))
                }
            default:
                break
            }
        }
    }
}

// MARK: - Gesture HUD Overlay View

struct PlayerGestureHUDView: View {
    let hud: PlayerGestureHUD?

    var body: some View {
        if let hud {
            Group {
                switch hud {
                case .skipBackward(let sec):
                    HStack {
                        skipBubble(icon: "gobackward.10", text: "−\(sec)s")
                            .padding(.leading, 28)
                        Spacer()
                    }
                case .skipForward(let sec):
                    HStack {
                        Spacer()
                        skipBubble(icon: "goforward.10", text: "+\(sec)s")
                            .padding(.trailing, 28)
                    }
                case .brightness(let val):
                    levelPill(icon: "sun.max.fill", label: "रोशनी", value: val)
                case .volume(let val):
                    levelPill(icon: val < 0.02 ? "speaker.slash.fill" : "speaker.wave.2.fill", label: "आवाज़", value: val)
                case .fitMode(let fill):
                    statusToast(icon: fill ? "arrow.up.left.and.arrow.down.right" : "rectangle.center.inset.filled",
                                text: fill ? "फ़िल (Fill)" : "फ़िट (Fit)")
                case .lockState(let locked):
                    statusToast(icon: locked ? "lock.fill" : "lock.open.fill",
                                text: locked ? "कंट्रोल लॉक" : "कंट्रोल अनलॉक")
                }
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private func skipBubble(icon: String, text: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 24, weight: .bold))
            Text(text)
                .font(.caption.weight(.bold).monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 16))
    }

    private func levelPill(icon: String, label: String, value: Double) -> some View {
        VStack {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 20)
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.2))
                        Capsule()
                            .fill(Theme.accent)
                            .frame(width: max(0, min(g.size.width, g.size.width * value)))
                    }
                }
                .frame(width: 96, height: 6)
                Text("\(Int((value * 100).rounded()))%")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 34, alignment: .trailing)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.black.opacity(0.76), in: Capsule())
            .padding(.top, 18)
            Spacer()
        }
    }

    private func statusToast(icon: String, text: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .foregroundStyle(Theme.accent)
            Text(text)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.black.opacity(0.76), in: Capsule())
    }
}

// MARK: - Unified Player Controls & Gesture Layer (Used by both AVPlayer and VLC)

struct PlayerInteractiveOverlay: View {
    static let speeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    var title: String
    var fullScreen: Bool
    var isPlaying: Bool
    var isBufferingOrGating: Bool
    var currentTime: Double
    var duration: Double
    var userSpeed: Float
    @Binding var showControls: Bool
    @Binding var isLocked: Bool
    @Binding var isZoomFill: Bool

    @ObservedObject var engine: DubEngine
    var dubEnabled: Bool
    var waitingForDub: Bool
    var targetLanguage: DubLanguage
    var showDubLag: Bool

    // Subtitle source, track picker, OCR language & screen-subtitles hint pill
    var sourceChoice: SubtitleSourceChoice = .auto
    var activeSource: ActiveSubtitleSource = .none
    var availableTracks: [SubtitleTrackOption] = []
    var selectedTrackID: String? = nil
    var ocrLanguage: OCRLanguageOption = .auto
    var showScreenHint: Bool = false
    var onSelectSource: ((SubtitleSourceChoice) -> Void)? = nil
    var onSelectTrack: ((String) -> Void)? = nil
    var onSelectOCRLanguage: ((OCRLanguageOption) -> Void)? = nil
    var onDismissScreenHint: (() -> Void)? = nil

    // Optional PiP (AVPlayer)
    var showPiPButton: Bool = false
    var isPiPActive: Bool = false
    var onTogglePiP: (() -> Void)? = nil

    // Callbacks
    var onTogglePlay: () -> Void
    var onSkip: (Double) -> Void
    var onScrubChanged: (Double, Bool) -> Void   // (fraction 0...1, isEditing)
    var onSelectSpeed: (Float) -> Void
    var onToggleFullScreen: () -> Void
    var onCloseFullScreen: () -> Void
    var onActivity: () -> Void

    @State private var hud: PlayerGestureHUD?
    @State private var hudTask: Task<Void, Never>?
    @State private var dragFraction: Double?

    var body: some View {
        ZStack {
            // 1. Gesture recognizer layer directly above the video surface
            PlayerGestureSurface(
                isLocked: isLocked,
                onSingleTap: {
                    withAnimation(.easeOut(duration: 0.18)) {
                        showControls.toggle()
                    }
                    if showControls { onActivity() }
                },
                onSkip: { delta in
                    onSkip(delta)
                    onActivity()
                },
                onTogglePlay: {
                    onTogglePlay()
                    onActivity()
                },
                onSetZoomFill: { fill in
                    isZoomFill = fill
                    onActivity()
                },
                onHUD: { item in
                    triggerHUD(item)
                }
            )

            // 2. Legibility gradients when unlocked controls are visible (non-hit-testing so gestures keep working)
            if showControls && !isLocked {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(0.68), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: fullScreen ? 84 : 56)
                    Spacer()
                    LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .top, endPoint: .bottom)
                        .frame(height: fullScreen ? 92 : 64)
                }
                .allowsHitTesting(false)
            }

            // 3. Always-visible small dub status pill + source badge (+ optional debug lag & tappable screen hint)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            DubStatusPill(
                                engine: engine,
                                dubEnabled: dubEnabled,
                                waitingForDub: waitingForDub,
                                targetLanguage: targetLanguage
                            )
                            if dubEnabled && activeSource != .none {
                                SourceBadgeView(activeSource: activeSource)
                            }
                        }
                        if showDubLag && dubEnabled {
                            DubLagOverlay(engine: engine)
                        }
                    }
                    .allowsHitTesting(false)
                    Spacer()
                }
                if showScreenHint && !isLocked, let onSelectSource {
                    ScreenSubtitlesHintPill(
                        onSwitch: {
                            onSelectSource(.screenOCR)
                            onActivity()
                        },
                        onDismiss: {
                            onDismissScreenHint?()
                            onActivity()
                        }
                    )
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, (showControls && !isLocked) ? (fullScreen ? 58 : 46) : 10)
            .animation(.easeOut(duration: 0.18), value: showControls)

            // 4. Buffering / First-Line Dub Gate Spinner when controls are hidden
            if isBufferingOrGating && (!showControls || isLocked) {
                ProgressView()
                    .controlSize(.large)
                    .tint(Theme.accent)
                    .allowsHitTesting(false)
            }

            // 5. Gesture feedback HUD (skip ±10s, brightness, volume, fit/fill, lock)
            PlayerGestureHUDView(hud: hud)

            // 6. Locked Mode: ONLY show the Unlock button when tapped
            if isLocked && showControls {
                VStack {
                    HStack {
                        Button {
                            withAnimation(.easeOut(duration: 0.18)) {
                                isLocked = false
                            }
                            triggerHUD(.lockState(false))
                            onActivity()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "lock.fill")
                                Text("अनलॉक")
                                    .font(.footnote.weight(.bold))
                            }
                            .foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 14)
                            .frame(minWidth: 44, minHeight: 44)
                            .background(Theme.accent, in: Capsule())
                            .shadow(color: .black.opacity(0.45), radius: 8)
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, fullScreen ? 16 : 10)
                    Spacer()
                }
            }

            // 7. Full Unlocked Transport Controls
            if showControls && !isLocked {
                unlockedControls
            }
        }
        .onDisappear {
            hudTask?.cancel()
            hudTask = nil
            dragFraction = nil
        }
    }

    private var unlockedControls: some View {
        ZStack {
            // Center transport buttons (≥ 48 pt targets)
            HStack(spacing: fullScreen ? 42 : 30) {
                Button {
                    onSkip(-10)
                    triggerHUD(.skipBackward(10))
                    onActivity()
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.system(size: fullScreen ? 28 : 23, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    onTogglePlay()
                    onActivity()
                } label: {
                    ZStack {
                        if isBufferingOrGating {
                            ProgressView()
                                .controlSize(.large)
                                .tint(Theme.accent)
                        } else {
                            Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: fullScreen ? 56 : 46))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 60, height: 60)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    onSkip(10)
                    triggerHUD(.skipForward(10))
                    onActivity()
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.system(size: fullScreen ? 28 : 23, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            // Top & Bottom bars
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    if fullScreen {
                        Button {
                            onCloseFullScreen()
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(.black.opacity(0.42), in: Circle())
                        }
                        .buttonStyle(.plain)

                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.leading, 4)
                    }

                    Spacer(minLength: 4)

                    // Subtitle Source + Track + OCR Language Menu in the Player Bar
                    if let onSelectSource {
                        Menu {
                            Section("सबटाइटल स्रोत") {
                                ForEach(SubtitleSourceChoice.allCases) { opt in
                                    Button {
                                        onSelectSource(opt)
                                        onActivity()
                                    } label: {
                                        HStack {
                                            Text(opt.title)
                                            if sourceChoice == opt {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            }
                            if availableTracks.count > 1, let onSelectTrack {
                                Section("सबटाइटल ट्रैक") {
                                    ForEach(availableTracks) { tr in
                                        Button {
                                            onSelectTrack(tr.id)
                                            onActivity()
                                        } label: {
                                            HStack {
                                                Text(tr.title)
                                                if selectedTrackID == tr.id {
                                                    Image(systemName: "checkmark")
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            if let onSelectOCRLanguage {
                                Menu("OCR भाषा (\(ocrLanguage.shortTitle))") {
                                    ForEach(OCRLanguageOption.allCases) { lang in
                                        Button {
                                            onSelectOCRLanguage(lang)
                                            onActivity()
                                        } label: {
                                            HStack {
                                                Text(lang.title)
                                                if ocrLanguage == lang {
                                                    Image(systemName: "checkmark")
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: activeSource == .screenOCR ? "text.viewfinder" : "captions.bubble")
                                    .font(.system(size: 13, weight: .semibold))
                                Text(sourceChoice.shortTitle)
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                    }

                    // Speed Menu
                    Menu {
                        ForEach(Self.speeds, id: \.self) { spd in
                            Button {
                                onSelectSpeed(spd)
                                onActivity()
                            } label: {
                                HStack {
                                    Text(speedLabel(spd))
                                    if abs(userSpeed - spd) < 0.04 {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Text(speedLabel(userSpeed))
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }

                    // Fit / Fill Toggle
                    Button {
                        isZoomFill.toggle()
                        triggerHUD(.fitMode(isZoomFill))
                        onActivity()
                    } label: {
                        Image(systemName: isZoomFill ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(isZoomFill ? Theme.accent : .white)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isZoomFill ? "Fit video" : "Fill screen")

                    // Picture-in-Picture (where AVPlayer allows)
                    if showPiPButton, let onTogglePiP {
                        Button {
                            onTogglePiP()
                            onActivity()
                        } label: {
                            Image(systemName: isPiPActive ? "pip.exit" : "pip.enter")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(isPiPActive ? Theme.accent : .white)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Picture in Picture")
                    }

                    // Lock Controls Button
                    Button {
                        withAnimation(.easeOut(duration: 0.18)) {
                            isLocked = true
                        }
                        triggerHUD(.lockState(true))
                        onActivity()
                    } label: {
                        Image(systemName: "lock.open")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Lock controls")
                }
                .padding(.horizontal, fullScreen ? 12 : 6)
                .padding(.top, fullScreen ? 8 : 2)

                Spacer()

                // Bottom scrubber bar
                HStack(spacing: 10) {
                    Text(LocalDubSession.clock(currentTime))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.white)

                    Slider(
                        value: Binding(
                            get: { dragFraction ?? (duration > 0 ? min(1, max(0, currentTime / duration)) : 0) },
                            set: { newVal in
                                dragFraction = newVal
                                onScrubChanged(newVal, true)
                            }
                        ),
                        in: 0...1,
                        onEditingChanged: { editing in
                            if !editing {
                                let finalFrac = dragFraction ?? (duration > 0 ? min(1, max(0, currentTime / duration)) : 0)
                                dragFraction = nil
                                onScrubChanged(finalFrac, false)
                            }
                            onActivity()
                        }
                    )
                    .tint(Theme.accent)

                    Text(LocalDubSession.clock(duration))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))

                    Button {
                        onToggleFullScreen()
                        onActivity()
                    } label: {
                        Image(systemName: fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(fullScreen ? "Exit fullscreen" : "Fullscreen")
                }
                .padding(.horizontal, fullScreen ? 16 : 10)
                .padding(.bottom, fullScreen ? 18 : 4)
            }
        }
    }

    private func speedLabel(_ s: Float) -> String {
        s == floor(s) ? "\(Int(s))×" : String(format: "%.2g×", s)
    }

    private func triggerHUD(_ item: PlayerGestureHUD) {
        hudTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) {
            hud = item
        }
        hudTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 950_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                hud = nil
            }
        }
    }
}
