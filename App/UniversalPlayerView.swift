import AVFoundation
import MobileVLCKit
import SwiftUI
import UIKit

/// Routes native mp4/mov/m4v files to lightweight AVPlayer (`LocalPlayerView`), and all other
/// video formats (MKV, AVI, TS, FLV, WMV, WebM, …) to MobileVLCKit (`VLCPlayerScreen`).
struct UniversalPlayerView: View {
    let url: URL
    @State private var forceVLC = false

    var body: some View {
        if !forceVLC && MediaFormat.usesNativeAVPlayer(url) {
            LocalPlayerView(url: url, onSwitchToVLC: { forceVLC = true })
        } else {
            VLCPlayerScreen(url: url)
        }
    }
}

// MARK: - VLC Player Screen + Gestures + Lock + Dub Options

struct VLCPlayerScreen: View {
    @EnvironmentObject var state: AppState
    @StateObject private var session: VLCDubSession
    @State private var showSource = false
    @State private var showControls = true
    @State private var isFullScreen = false
    @State private var isLocked = false
    @State private var isZoomFill = false
    @State private var orbPanelOpen = false
    @State private var hideTask: Task<Void, Never>?

    private static let speeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    init(url: URL) {
        _session = StateObject(wrappedValue: VLCDubSession(url: url))
    }

    var body: some View {
        VStack(spacing: 0) {
            videoPlayerArea(fullScreen: false)
                .aspectRatio(16 / 9, contentMode: .fit)
                .background(.black)

            if !session.finished && session.duration > 0 && session.processedUntil > 0 {
                ProgressView(value: min(1, session.processedUntil / max(session.duration, 1)))
                    .tint(Theme.accent)
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
            }

            DubStrip(
                engine: session.engine,
                status: session.displayStatus,
                warning: session.error ?? session.warning,
                showSource: showSource
            )

            List {
                if let lang = session.sourceLanguage {
                    LabeledContent("वीडियो की भाषा", value: LangUtil.displayName(lang))
                        .listRowBackground(Theme.card)
                }
                if session.usingCaptions {
                    LabeledContent("तरीका", value: "वीडियो की सबटाइटल से (तेज़)")
                        .listRowBackground(Theme.card)
                }

                Toggle("डब आवाज़ चालू", isOn: Binding(
                    get: { session.dubEnabled },
                    set: { session.setDubEnabled($0, state: state) }
                ))
                .listRowBackground(Theme.card)

                Picker("डब की भाषा", selection: Binding(
                    get: { state.target },
                    set: { newLang in
                        guard newLang != state.target else { return }
                        state.target = newLang
                        session.restart(state: state)
                    }
                )) {
                    ForEach(DubLanguage.allCases, id: \.self) { l in Text(l.hindiName).tag(l) }
                }
                .listRowBackground(Theme.card)

                Picker("स्पीड (Speed)", selection: Binding(
                    get: { session.userSpeed },
                    set: { session.setUserSpeed($0) }
                )) {
                    ForEach(Self.speeds, id: \.self) { s in
                        Text(s == floor(s) ? "\(Int(s))×" : String(format: "%.2g×", s)).tag(s)
                    }
                }
                .listRowBackground(Theme.card)

                if session.currentTime > 10 && session.duration > 0 {
                    Button {
                        WatchProgressStore.shared.remove(for: session.url)
                        session.seekFraction(0)
                    } label: {
                        Label("शुरू से चलाएँ (0:00)", systemImage: "arrow.counterclockwise")
                            .foregroundStyle(Theme.accent)
                    }
                    .listRowBackground(Theme.card)
                }

                if session.audioTracks.count > 1 {
                    Picker("वीडियो ऑडियो ट्रैक", selection: Binding(
                        get: { session.selectedAudioTrack },
                        set: { session.selectAudioTrack($0) }
                    )) {
                        ForEach(session.audioTracks, id: \.index) { t in
                            Text(t.name).tag(t.index)
                        }
                    }
                    .listRowBackground(Theme.card)
                }

                if !session.subtitleTracks.isEmpty {
                    Picker("वीडियो सबटाइटल दिखाएँ", selection: Binding(
                        get: { session.selectedSubtitleTrack },
                        set: { session.selectSubtitleTrack($0) }
                    )) {
                        ForEach(session.subtitleTracks, id: \.index) { t in
                            Text(t.name).tag(t.index)
                        }
                    }
                    .listRowBackground(Theme.card)
                }

                Toggle("मूल लाइन भी दिखाएँ", isOn: $showSource)
                    .listRowBackground(Theme.card)

                Section("लाइनें") {
                    LinesList(engine: session.engine) { lineStart in
                        if session.duration > 0 {
                            session.seekFraction(lineStart / session.duration)
                        }
                    }
                    .listRowBackground(Theme.card)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
        .background(Theme.deep.ignoresSafeArea())
        .translationHost(session.translator)
        .navigationTitle(session.url.deletingPathExtension().lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isFullScreen = true
                    showControls = true
                    scheduleHideControls()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .frame(minWidth: 36, minHeight: 44)
                }
                .accessibilityLabel("Fullscreen")
            }
        }
        .keepScreenAwake()
        .fullScreenCover(isPresented: $isFullScreen) {
            ZStack {
                Color.black.ignoresSafeArea()
                videoPlayerArea(fullScreen: true)
                    .ignoresSafeArea()

                if session.showCaptionsOverlay, let line = session.engine.current, session.dubEnabled {
                    VStack {
                        Spacer()
                        Text(line.text)
                            .font(.system(size: 18, weight: .semibold))
                            .lineSpacing(4)
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.74), in: RoundedRectangle(cornerRadius: 10))
                            .padding(.bottom, (showControls && !isLocked) ? 78 : 26)
                    }
                    .allowsHitTesting(false)
                }

                if !isLocked {
                    FullscreenAssistantOrb(
                        controlsVisible: showControls,
                        panelOpen: $orbPanelOpen,
                        dubEnabled: session.dubEnabled,
                        onToggleDub: { session.setDubEnabled($0, state: state) },
                        dubLanguage: state.target,
                        onSelectLanguage: { newLang in
                            state.target = newLang
                            session.restart(state: state)
                        },
                        captionsEnabled: session.showCaptionsOverlay,
                        onToggleCaptions: { session.setCaptionsOverlay($0) },
                        playbackSpeed: session.userSpeed,
                        onSelectSpeed: { session.setUserSpeed($0) },
                        statusText: !session.displayStatus.isEmpty
                            ? session.displayStatus
                            : (session.dubEnabled ? "डब चालू · \(state.target.hindiName)" : "डब बंद"),
                        onInteract: { scheduleHideControls() }
                    )
                }
            }
            .keepScreenAwake()
        }
        .onAppear {
            session.start(state: state)
            scheduleHideControls()
        }
        .onDisappear {
            guard !isFullScreen else { return }
            hideTask?.cancel()
            session.close()
        }
    }

    @ViewBuilder
    private func videoPlayerArea(fullScreen: Bool) -> some View {
        ZStack {
            VLCVideoSurface(
                session: session,
                isFullScreenSurface: fullScreen,
                isZoomFill: isZoomFill
            )

            PlayerInteractiveOverlay(
                title: session.url.deletingPathExtension().lastPathComponent,
                fullScreen: fullScreen,
                isPlaying: session.isPlaying,
                isBufferingOrGating: session.buffering || (session.dubEnabled && session.waiting),
                currentTime: session.currentTime,
                duration: session.duration,
                userSpeed: session.userSpeed,
                showControls: $showControls,
                isLocked: $isLocked,
                isZoomFill: $isZoomFill,
                engine: session.engine,
                dubEnabled: session.dubEnabled,
                waitingForDub: session.waiting && session.dubEnabled,
                targetLanguage: state.target,
                showDubLag: state.showDubLag,
                showPiPButton: false,
                isPiPActive: false,
                onTogglePiP: nil,
                onTogglePlay: { session.togglePlay() },
                onSkip: { session.skip(by: $0) },
                onScrubChanged: { frac, editing in
                    session.scrub(to: Float(frac))
                    session.finishScrub(editing: editing)
                },
                onSelectSpeed: { session.setUserSpeed($0) },
                onToggleFullScreen: {
                    orbPanelOpen = false
                    isFullScreen.toggle()
                    showControls = true
                    scheduleHideControls()
                },
                onCloseFullScreen: {
                    orbPanelOpen = false
                    isFullScreen = false
                },
                onActivity: { scheduleHideControls() }
            )
        }
    }

    private func scheduleHideControls() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, !session.isScrubbing, !orbPanelOpen else { return }
            if session.isPlaying || isLocked {
                withAnimation(.easeOut(duration: 0.2)) { showControls = false }
            }
        }
    }
}

// MARK: - UIKit Video Drawable Surface (with Pinch Fit/Fill Support)

struct VLCVideoSurface: UIViewRepresentable {
    @ObservedObject var session: VLCDubSession
    let isFullScreenSurface: Bool
    let isZoomFill: Bool

    final class ContainerView: UIView {
        let drawable = UIView()
        var zoomFill = false
        var naturalVideoSize: CGSize = .zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
            clipsToBounds = true
            isUserInteractionEnabled = false
            drawable.backgroundColor = .black
            drawable.isUserInteractionEnabled = false
            addSubview(drawable)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            drawable.bounds = bounds
            drawable.center = CGPoint(x: bounds.midX, y: bounds.midY)
            applyZoom()
        }

        func applyZoom() {
            guard zoomFill, bounds.width > 1, bounds.height > 1 else {
                if drawable.transform != .identity {
                    drawable.transform = .identity
                }
                return
            }
            let vw = naturalVideoSize.width > 1 ? naturalVideoSize.width : 16
            let vh = naturalVideoSize.height > 1 ? naturalVideoSize.height : 9
            let containerAspect = bounds.width / bounds.height
            let videoAspect = vw / vh
            let rawScale = containerAspect > videoAspect ? (containerAspect / videoAspect) : (videoAspect / containerAspect)
            let scale = min(1.55, max(1.01, rawScale))
            let target = CGAffineTransform(scaleX: scale, y: scale)
            if drawable.transform != target {
                drawable.transform = target
            }
        }
    }

    func makeUIView(context: Context) -> ContainerView {
        let v = ContainerView()
        v.zoomFill = isZoomFill
        v.naturalVideoSize = session.videoSize
        if isFullScreenSurface {
            session.attachFullScreenView(v.drawable)
        } else {
            session.attachInlineView(v.drawable)
        }
        return v
    }

    func updateUIView(_ uiView: ContainerView, context: Context) {
        uiView.naturalVideoSize = session.videoSize
        if uiView.zoomFill != isZoomFill {
            uiView.zoomFill = isZoomFill
            UIView.animate(withDuration: 0.18) {
                uiView.applyZoom()
            }
        } else {
            uiView.applyZoom()
        }
    }

    static func dismantleUIView(_ uiView: ContainerView, coordinator: ()) {
        let drawable = uiView.drawable
        Task { @MainActor in
            NotificationCenter.default.post(name: .vlcSurfaceDismantled, object: drawable)
        }
    }
}

private extension Notification.Name {
    static let vlcSurfaceDismantled = Notification.Name("VaaniDub.vlcSurfaceDismantled")
}

// MARK: - VLC Playback + Dub Pipeline Session

@MainActor
final class VLCDubSession: NSObject, ObservableObject, DubPlayback, VLCMediaPlayerDelegate {
    struct TrackItem: Equatable {
        let index: Int
        let name: String
    }

    let url: URL
    let player = VLCMediaPlayer()
    let engine = DubEngine()
    let translator = TranslatorBridge()

    @Published var isPlaying = false
    @Published var buffering = true
    @Published var waiting = true
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var position: Float = 0
    @Published var isScrubbing = false
    @Published var videoSize: CGSize = .zero

    @Published var status = ""
    @Published var warning: String?
    @Published var error: String?
    @Published var processedUntil: Double = 0
    @Published var finished = false
    @Published var sourceLanguage: String?
    @Published var usingCaptions = false
    @Published var dubEnabled = true
    @Published var userSpeed: Float = 1.0
    @Published var showCaptionsOverlay = true

    @Published var audioTracks: [TrackItem] = []
    @Published var selectedAudioTrack: Int = -1
    @Published var subtitleTracks: [TrackItem] = []
    @Published var selectedSubtitleTrack: Int = -1

    private weak var inlineView: UIView?
    private weak var fullScreenView: UIView?
    private var dismantleObserver: NSObjectProtocol?

    private var tickTimer: Timer?
    private var fadeTimer: Timer?
    private var work: Task<Void, Never>?
    private var audioExtractor: VLCAudioExtractor?

    private var target: DubLanguage = .hi
    private var currentRate: Float = 1
    private var fadeFrom: Float = 1
    private var fadeTo: Float = 1
    private var fadeStep = 0
    private var currentDuckTarget: Float = 1
    private var startedOnce = false
    private var userPaused = false
    private var pendingResumeSec: Double?
    private var initialStartOffset: Double = 0
    private var gatedPauseApplied = false
    private var seekGuardTarget: Double?
    private var seekGuardUntil: Double = 0

    init(url: URL) {
        self.url = url
        super.init()
        engine.playback = self
        player.delegate = self
        player.media = VLCMedia(url: url)
        if let fastDur = SubtitleExtractor.mkvDuration(url: url) {
            self.duration = fastDur
        }
        dismantleObserver = NotificationCenter.default.addObserver(
            forName: .vlcSurfaceDismantled, object: nil, queue: .main
        ) { [weak self] note in
            let view = note.object as? UIView
            MainActor.assumeIsolated {
                guard let self else { return }
                if let view, view === self.fullScreenView {
                    self.fullScreenView = nil
                    if let iv = self.inlineView { self.player.drawable = iv }
                }
            }
        }
    }

    var displayStatus: String {
        if !dubEnabled { return "डब बंद है — मूल आवाज़ चल रही है" }
        if !status.isEmpty { return status }
        if waiting { return "डब तैयार हो रहा है…" }
        return ""
    }

    func attachInlineView(_ v: UIView) {
        inlineView = v
        if fullScreenView == nil {
            player.drawable = v
        }
    }

    func attachFullScreenView(_ v: UIView) {
        fullScreenView = v
        player.drawable = v
    }

    // MARK: - Lifecycle

    func start(state: AppState) {
        guard !startedOnce else { return }
        startedOnce = true
        configureEngine(state: state)

        if let resumeSec = WatchProgressStore.shared.resumePosition(for: url) {
            pendingResumeSec = resumeSec
            initialStartOffset = resumeSec
            currentTime = resumeSec
            if duration > 0 { position = Float(min(1, max(0, resumeSec / duration))) }
            engine.seek(to: resumeSec)
        }

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)

        waiting = dubEnabled
        gatedPauseApplied = false

        // Spin up VLC decoder so first video frame & tracks load, then hold on tick until first dub line is ready
        _ = player.play()
        applyVolumeImmediate(dubEnabled ? 0.0 : 1.0)

        startTickTimer()
        launchDubPipeline(state: state)
    }

    private func configureEngine(state: AppState) {
        target = state.target
        if state.target == .hi { VoiceLibrary.warmUp(state.voiceIDs["hi"]) }
        engine.language = state.target
        engine.voiceMode = state.voiceMode
        engine.originalLevel = Float(state.origVolume)
        engine.autoSlow = state.autoSlow
        engine.preferredVoiceID = state.voiceIDs[state.target.rawValue].flatMap { $0.isEmpty ? nil : $0 }
        engine.userSpeed = userSpeed
    }

    private func launchDubPipeline(state: AppState) {
        work?.cancel()
        audioExtractor?.cancel()
        audioExtractor = nil
        guard dubEnabled else {
            status = ""
            waiting = false
            finished = true
            applyVolumeImmediate(1.0)
            return
        }
        let model = state.model.rawValue
        let hinglish = state.hinglish
        let perChar = state.voiceMode == .perChar
        work = Task { [weak self] in
            await self?.pipeline(model: model, hinglish: hinglish, perChar: perChar)
        }
    }

    func restart(state: AppState) {
        let keepTime = currentTime
        work?.cancel(); work = nil
        audioExtractor?.cancel(); audioExtractor = nil
        engine.stop()
        engine.setLines([])
        usingCaptions = false
        finished = false
        waiting = dubEnabled
        gatedPauseApplied = false
        processedUntil = 0
        status = "डब तैयार हो रहा है…"
        error = nil
        warning = nil
        sourceLanguage = nil
        initialStartOffset = keepTime
        engine.seek(to: keepTime)
        configureEngine(state: state)
        launchDubPipeline(state: state)
    }

    func setDubEnabled(_ enabled: Bool, state: AppState) {
        dubEnabled = enabled
        if !enabled {
            waiting = false
            gatedPauseApplied = false
            work?.cancel(); work = nil
            audioExtractor?.cancel(); audioExtractor = nil
            engine.stop()
            applyVolumeImmediate(1.0)
            currentRate = 1.0
            applyEffectiveRate()
            if !userPaused && !player.isPlaying {
                _ = player.play()
            }
        } else if engine.lines.isEmpty {
            restart(state: state)
        } else if !isPlaybackUngated(at: currentTime) {
            waiting = true
            gatedPauseApplied = false
        }
    }

    func setUserSpeed(_ speed: Float) {
        userSpeed = speed
        engine.userSpeed = speed
        applyEffectiveRate()
    }

    func setCaptionsOverlay(_ enabled: Bool) {
        showCaptionsOverlay = enabled
        if !enabled && selectedSubtitleTrack != -1 {
            selectSubtitleTrack(-1)
        }
    }

    private func applyEffectiveRate() {
        let targetRate = max(0.25, min(3.0, currentRate * userSpeed))
        if abs(player.rate - targetRate) > 0.01 {
            player.rate = targetRate
        }
    }

    func close() {
        WatchProgressStore.shared.record(url: url, position: currentTime, duration: duration, force: true)
        work?.cancel(); work = nil
        audioExtractor?.cancel(); audioExtractor = nil
        tickTimer?.invalidate(); tickTimer = nil
        fadeTimer?.invalidate(); fadeTimer = nil
        if let dismantleObserver { NotificationCenter.default.removeObserver(dismantleObserver) }
        dismantleObserver = nil
        engine.shutdown()
        translator.stop()
        player.stop()
        player.drawable = nil
        player.delegate = nil
    }

    // MARK: - Transport Controls

    func togglePlay() {
        if player.isPlaying || (!userPaused && waiting) {
            player.pause()
            userPaused = true
            isPlaying = false
            WatchProgressStore.shared.record(url: url, position: currentTime, duration: duration, force: true)
        } else {
            userPaused = false
            if player.state == .ended {
                player.position = 0
                currentTime = 0
                engine.seek(to: 0)
            }
            if dubEnabled && !isPlaybackUngated(at: currentTime) {
                waiting = true
                gatedPauseApplied = false
            } else {
                waiting = false
                gatedPauseApplied = false
                applyVolumeImmediate(1.0)
                _ = player.play()
                applyEffectiveRate()
                isPlaying = true
            }
        }
    }

    func skip(by seconds: Double) {
        let targetSec: Double
        if duration > 0 {
            targetSec = max(0, min(duration, currentTime + seconds))
            player.time = VLCTime(int: Int32(clamping: Int(targetSec * 1000)))
            currentTime = targetSec
            position = Float(targetSec / duration)
        } else {
            targetSec = max(0, currentTime + seconds)
            if seconds > 0 {
                player.jumpForward(Int32(seconds))
            } else {
                player.jumpBackward(Int32(-seconds))
            }
            currentTime = targetSec
        }
        afterUserSeek(to: targetSec)
    }

    func seekFraction(_ frac: Double) {
        let clamped = Float(max(0, min(1, frac)))
        position = clamped
        let targetSec = duration > 0 ? Double(clamped) * duration : currentTime
        currentTime = targetSec
        player.position = clamped
        afterUserSeek(to: targetSec)
    }

    func scrub(to newPos: Float) {
        isScrubbing = true
        position = max(0, min(1, newPos))
        if duration > 0 {
            currentTime = Double(position) * duration
        }
    }

    func finishScrub(editing: Bool) {
        if !editing {
            player.position = position
            isScrubbing = false
            afterUserSeek(to: currentTime)
        } else {
            isScrubbing = true
        }
    }

    private func afterUserSeek(to targetSec: Double) {
        seekGuardTarget = targetSec
        seekGuardUntil = CFAbsoluteTimeGetCurrent() + 0.65
        engine.seek(to: targetSec)
        WatchProgressStore.shared.record(url: url, position: targetSec, duration: duration, force: true)
        if dubEnabled && !isPlaybackUngated(at: targetSec) {
            waiting = true
            gatedPauseApplied = false
        }
    }

    func selectAudioTrack(_ index: Int) {
        selectedAudioTrack = index
        player.currentAudioTrackIndex = numericCast(index)
    }

    func selectSubtitleTrack(_ index: Int) {
        selectedSubtitleTrack = index
        player.currentVideoSubTitleIndex = numericCast(index)
    }

    // MARK: - Periodic Sync & Playback Gate

    private func isPlaybackUngated(at t: Double) -> Bool {
        guard dubEnabled else { return true }
        let transcriptReady = finished || processedUntil > t + 3.5
        guard transcriptReady else { return false }
        return engine.isFirstUpcomingLineReady(at: t)
    }

    private func startTickTimer() {
        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncFromPlayer() }
        }
    }

    private func syncFromPlayer() {
        let playingNow = player.isPlaying
        let st = player.state
        let isBuf = (st == .opening || st == .buffering) && !playingNow && !waiting
        if buffering != isBuf { buffering = isBuf }
        if st == .error && error == nil {
            error = "यह वीडियो चलाने में दिक्कत आई।"
            waiting = false
        }

        let vSize = player.videoSize
        if vSize.width > 0 && vSize.height > 0 && vSize != videoSize {
            videoSize = vSize
        }

        let mediaObj: VLCMedia? = player.media
        let lenObj: VLCTime? = mediaObj?.length
        let lenMs = Int(lenObj?.intValue ?? 0)
        if lenMs > 0 {
            let d = Double(lenMs) / 1000.0
            if abs(d - duration) > 0.5 { duration = d }
        }

        // Apply saved initial resume seek as soon as VLC media becomes active
        if let resumeSec = pendingResumeSec, (playingNow || st == .paused || st == .playing) {
            pendingResumeSec = nil
            seekGuardTarget = resumeSec
            seekGuardUntil = CFAbsoluteTimeGetCurrent() + 0.75
            player.time = VLCTime(int: Int32(clamping: Int(resumeSec * 1000)))
            currentTime = resumeSec
            if duration > 0 { position = Float(min(1, max(0, resumeSec / duration))) }
        }

        let tObj: VLCTime? = player.time
        let ms = Int(tObj?.intValue ?? 0)
        if !isScrubbing && pendingResumeSec == nil && ms >= 0 {
            let reported = Double(ms) / 1000.0
            let settlingSeek: Bool
            if let target = seekGuardTarget, CFAbsoluteTimeGetCurrent() < seekGuardUntil {
                if abs(reported - target) < 2.0 {
                    seekGuardTarget = nil
                    settlingSeek = false
                } else {
                    settlingSeek = true
                }
            } else {
                seekGuardTarget = nil
                settlingSeek = false
            }

            if !settlingSeek {
                if playingNow || reported > 0 || currentTime == 0 {
                    currentTime = reported
                }
                let pos = player.position
                if pos.isFinite && pos >= 0 && pos <= 1 && (playingNow || pos > 0 || position == 0) {
                    position = pos
                }
            }
        }

        if playingNow && !waiting && currentTime > 1.5 {
            WatchProgressStore.shared.record(url: url, position: currentTime, duration: duration)
        }

        refreshTracksIfNeeded()

        if dubEnabled {
            let needTranscriptWait = !finished && currentTime > processedUntil - 0.5
            let firstReady = engine.isFirstUpcomingLineReady(at: currentTime)

            if needTranscriptWait {
                waiting = true
                if playingNow { player.pause(); gatedPauseApplied = true }
            } else if waiting {
                if isPlaybackUngated(at: currentTime) {
                    waiting = false
                    gatedPauseApplied = false
                    if engine.current == nil { applyVolumeImmediate(1.0) }
                    if !userPaused && !player.isPlaying {
                        _ = player.play()
                        applyEffectiveRate()
                    }
                } else if playingNow && !gatedPauseApplied {
                    player.pause()
                    gatedPauseApplied = true
                }
            } else if !firstReady,
                      let nextLine = engine.firstUpcomingLine(at: currentTime, within: 0.35),
                      currentTime >= nextLine.start - 0.05 {
                waiting = true
                if playingNow { player.pause(); gatedPauseApplied = true }
            }

            let effectivePlaying = player.isPlaying && !waiting
            if isPlaying != effectivePlaying { isPlaying = effectivePlaying }
            engine.tick(time: currentTime, playing: effectivePlaying)
        } else {
            if isPlaying != playingNow { isPlaying = playingNow }
        }
    }

    private func refreshTracksIfNeeded() {
        let rawAudioNames: [Any]? = player.audioTrackNames
        let rawAudioIdxs: [Any]? = player.audioTrackIndexes
        if let names = rawAudioNames, let idxs = rawAudioIdxs, names.count == idxs.count, !names.isEmpty {
            let built: [TrackItem] = zip(idxs, names).compactMap { idxAny, nameAny in
                guard let n = (idxAny as? NSNumber)?.intValue else { return nil }
                return TrackItem(index: n, name: "\(nameAny)")
            }
            if built != audioTracks { audioTracks = built }
            let cur = Int(player.currentAudioTrackIndex)
            if selectedAudioTrack != cur { selectedAudioTrack = cur }
        }

        let rawSubNames: [Any]? = player.videoSubTitlesNames
        let rawSubIdxs: [Any]? = player.videoSubTitlesIndexes
        if let names = rawSubNames, let idxs = rawSubIdxs, names.count == idxs.count, !names.isEmpty {
            let built: [TrackItem] = zip(idxs, names).compactMap { idxAny, nameAny in
                guard let n = (idxAny as? NSNumber)?.intValue else { return nil }
                return TrackItem(index: n, name: "\(nameAny)")
            }
            if built != subtitleTracks { subtitleTracks = built }
            let cur = Int(player.currentVideoSubTitleIndex)
            if selectedSubtitleTrack != cur { selectedSubtitleTrack = cur }
        }
    }

    nonisolated func mediaPlayerStateChanged(_ aNotification: Notification) {
        Task { @MainActor [weak self] in
            self?.syncFromPlayer()
        }
    }

    // MARK: - DubPlayback (VLC Audio Ducking + Auto-Slow)

    func setOriginalLevel(_ level: Float) {
        let targetLevel = dubEnabled ? max(0, min(1, level)) : 1.0
        fadeTimer?.invalidate()
        fadeFrom = currentDuckTarget
        fadeTo = targetLevel
        fadeStep = 0
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] tm in
            MainActor.assumeIsolated {
                guard let self else { tm.invalidate(); return }
                self.fadeStep += 1
                let k = Float(min(1, Double(self.fadeStep) / 6.0))
                let cur = self.fadeFrom + (self.fadeTo - self.fadeFrom) * k
                self.applyVolumeImmediate(cur)
                if self.fadeStep >= 6 { tm.invalidate() }
            }
        }
    }

    private func applyVolumeImmediate(_ level: Float) {
        currentDuckTarget = level
        let pct = max(0, min(100, Int((level * 100.0).rounded())))
        let audioOpt: VLCAudio? = player.audio
        if let audio = audioOpt {
            audio.volume = numericCast(pct)
        }
    }

    func setRate(_ rate: Float) {
        currentRate = rate
        if player.isPlaying {
            applyEffectiveRate()
        }
    }

    // MARK: - Dub Pipeline (Cache -> Subtitles -> Fast-Start Whisper Fallback)

    private func pipeline(model: String, hinglish: Bool, perChar: Bool) async {
        do {
            // 1. Cached dub lines from an earlier session
            if let cached = DubCache.load(video: url, target: target, model: model) {
                sourceLanguage = cached.language
                engine.setLines(cached.lines)
                processedUntil = max(duration, cached.lines.last?.end ?? 0) + 1
                finished = true
                status = ""
                return
            }

            // 2. Embedded MKV / sidecar subtitle dubbing (fast, no audio re-encoding needed)
            status = "डब तैयार हो रहा है…"
            if let extracted = await SubtitleExtractor.extract(for: url, preferredLang: target.rawValue),
               !extracted.cues.isEmpty {
                try await runSubtitleDub(extracted, model: model, hinglish: hinglish)
                return
            }

            // 3. Fallback: extract 16 kHz mono audio (AVFoundation -> headless VLC transcode) + WhisperKit
            let modelReady = await Transcriber.shared.isLoaded(model)
            status = modelReady ? "वीडियो की आवाज़ डब के लिए निकाल रहा हूँ…" : "आवाज़ पहचानने वाला मॉडल तैयार हो रहा है…"
            let loader = Task { () throws -> Void in
                try await Transcriber.shared.load(model: model) { p in
                    Task { @MainActor [weak self] in
                        guard let self, !self.finished, p < 1 else { return }
                        self.status = "आवाज़ पहचानने वाला मॉडल डाउनलोड हो रहा है (सिर्फ़ पहली बार)… \(Int(p * 100))%"
                    }
                }
            }

            let extractor = VLCAudioExtractor()
            self.audioExtractor = extractor
            let samples: [Float]
            do {
                samples = try await extractor.extract16kMono(url: url)
            } catch is CancellationError {
                loader.cancel()
                return
            } catch {
                loader.cancel()
                warning = "इस फॉर्मैट से डब के लिए ऑडियो नहीं निकल पाया — वीडियो मूल आवाज़ में चल रहा है।"
                status = ""
                finished = true
                return
            }
            self.audioExtractor = nil

            let sr = Double(AudioExtractor.sampleRate)
            let sampleDuration = Double(samples.count) / sr
            if duration <= 0 && sampleDuration > 0 { duration = sampleDuration }

            let readyNow = await Transcriber.shared.isLoaded(model)
            if !modelReady && !readyNow {
                status = "आवाज़ पहचानने वाला मॉडल तैयार हो रहा है… (पहली बार 1–2 मिनट)"
            }
            try await loader.value

            var language: String?
            var translate = false
            var englishPivot = false
            var all: [DubLine] = []

            let effDuration = max(duration, sampleDuration)
            let startSample: Int
            if initialStartOffset > 12.0 && initialStartOffset < effDuration - 5.0 {
                startSample = max(0, min(samples.count, Int((initialStartOffset - 1.0) * sr)))
            } else {
                startSample = 0
            }
            var pos = startSample
            var chunkIndex = 0

            while pos < samples.count {
                if Task.isCancelled { return }
                // Short ~9 s first chunk for fast time-to-first-dub, then 28 s chunks continuously
                let targetSec: Double = (chunkIndex == 0) ? 9.0 : 28.0
                let minCutSec: Double = (chunkIndex == 0) ? 4.5 : 6.0
                let windowSec: Int = (chunkIndex == 0) ? Int(1.5 * sr) : Int(2.0 * sr)

                var end = min(samples.count, pos + Int(targetSec * sr))
                if end < samples.count {
                    let cut = AudioExtractor.quietCut(samples, near: end, window: windowSec)
                    if cut > pos + Int(minCutSec * sr) { end = cut }
                }
                status = chunkIndex == 0
                    ? "डब तैयार हो रहा है…"
                    : "आगे की डब तैयार हो रही है… \(LocalDubSession.clock(Double(pos) / sr)) / \(LocalDubSession.clock(effDuration))"

                let result = try await Transcriber.shared.transcribe(Array(samples[pos..<end]), language: language, toEnglish: englishPivot)
                if language == nil && !result.segments.isEmpty {
                    language = result.language
                    sourceLanguage = result.language
                    (translate, englishPivot) = await setUpTranslation(from: result.language)
                    if englishPivot {
                        let again = try await Transcriber.shared.transcribe(Array(samples[pos..<end]), language: language, toEnglish: true)
                        all += try await makeLines(again.segments, offset: Double(pos) / sr, chunkEnd: Double(end) / sr,
                                                   samples: samples, startID: all.count, translate: translate,
                                                   sourceIsEnglish: true, hinglish: hinglish, perChar: perChar)
                        pos = end
                        chunkIndex += 1
                        processedUntil = Double(end) / sr
                        continue
                    }
                }
                let srcIsEnglish = englishPivot || LangUtil.same(language, "en")
                all += try await makeLines(result.segments, offset: Double(pos) / sr, chunkEnd: Double(end) / sr,
                                           samples: samples, startID: all.count, translate: translate,
                                           sourceIsEnglish: srcIsEnglish, hinglish: hinglish, perChar: perChar)
                pos = end
                chunkIndex += 1
                processedUntil = Double(end) / sr
                if !waiting { status = "" }
            }

            finished = true
            status = ""
            if all.isEmpty { warning = "इस वीडियो में बोली नहीं मिली।" }
            if startSample == 0 {
                DubCache.save(video: url, target: target, model: model, language: language ?? "", lines: all)
            }
        } catch is CancellationError {
            return
        } catch {
            self.warning = error.localizedDescription
            status = ""
            finished = true
        }
    }

    private func runSubtitleDub(_ extracted: ExtractedSubtitles, model: String, hinglish: Bool) async throws {
        usingCaptions = true
        let src = extracted.language ?? "en"
        sourceLanguage = src
        let needTranslate: Bool
        if LangUtil.same(src, target.rawValue) {
            needTranslate = false
        } else {
            needTranslate = await translator.prepare(source: LangUtil.appleLanguage(fromWhisper: src), target: target.localeLanguage)
            if !needTranslate {
                warning = "इस सबटाइटल भाषा का अनुवाद उपलब्ध नहीं है — मूल सबटाइटल बोल रहा हूँ।"
            }
        }

        status = "डब तैयार हो रहा है…"
        let cues = extracted.cues
        let srcIsEn = LangUtil.same(src, "en")
        var allLines: [DubLine] = []
        var idx = 0

        // If resuming deep into a subtitled MKV, translate cues around the resume point first!
        if initialStartOffset > 30,
           let resumeIdx = cues.firstIndex(where: { $0.end >= initialStartOffset }),
           resumeIdx > 15 {
            let firstUpper = min(cues.count, resumeIdx + 15)
            let prioritySlice = Array(cues[resumeIdx..<firstUpper])
            var pTexts = prioritySlice.map(\.text)
            if needTranslate {
                pTexts = (try? await translator.translate(pTexts)) ?? pTexts
            }
            if target == .hi && hinglish {
                pTexts = zip(pTexts, prioritySlice).map { Hinglish.shared.convert($0.0, english: srcIsEn ? $0.1.text : nil) }
            }
            let priorityBuilt = prioritySlice.enumerated().map { offset, cue in
                DubLine(id: resumeIdx + offset, start: cue.start, end: cue.end, source: cue.text, text: pTexts[offset], pitch: nil)
            }.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            engine.append(priorityBuilt)
            processedUntil = prioritySlice.last?.end ?? initialStartOffset + 20
        }

        while idx < cues.count {
            if Task.isCancelled { return }
            let batchSize = idx == 0 ? 15 : 40
            let upper = min(cues.count, idx + batchSize)
            let slice = Array(cues[idx..<upper])
            var texts = slice.map(\.text)
            if needTranslate {
                do {
                    texts = try await translator.translate(texts)
                } catch {
                    warning = "अनुवाद नहीं हो पाया — मूल सबटाइटल बोल रहा हूँ।"
                }
            }
            if target == .hi && hinglish {
                texts = zip(texts, slice).map { Hinglish.shared.convert($0.0, english: srcIsEn ? $0.1.text : nil) }
            }
            let existingIDs = Set(engine.lines.map(\.id))
            let built = slice.enumerated().map { offset, cue in
                DubLine(id: idx + offset, start: cue.start, end: cue.end, source: cue.text, text: texts[offset], pitch: nil)
            }.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }

            let newForEngine = built.filter { !existingIDs.contains($0.id) }
            if !newForEngine.isEmpty {
                engine.append(newForEngine)
            }
            allLines.append(contentsOf: built)
            processedUntil = max(processedUntil, slice.last?.end ?? 0)
            idx = upper
            if !waiting { status = "" }
        }

        finished = true
        status = ""
        DubCache.save(video: url, target: target, model: model, language: src, lines: allLines)
    }

    private func setUpTranslation(from lang: String) async -> (Bool, Bool) {
        if LangUtil.same(lang, target.rawValue) { return (false, false) }
        if await translator.prepare(source: LangUtil.appleLanguage(fromWhisper: lang), target: target.localeLanguage) {
            return (true, false)
        }
        if target == .en { return (false, true) }
        if await translator.prepare(source: Locale.Language(identifier: "en"), target: target.localeLanguage) {
            warning = "\(LangUtil.displayName(lang)) से सीधा अनुवाद नहीं होता, इसलिए पहले English में बदलकर अनुवाद हो रहा है।"
            return (true, true)
        }
        warning = "इस भाषा का अनुवाद फोन पर उपलब्ध नहीं है — मूल भाषा में ही बोल रहा हूँ।"
        return (false, false)
    }

    private func makeLines(_ heard: [HeardSegment], offset: Double, chunkEnd: Double, samples: [Float], startID: Int,
                           translate: Bool, sourceIsEnglish: Bool, hinglish: Bool, perChar: Bool) async throws -> [DubLine] {
        let merged = LocalDubSession.merge(heard.map {
            HeardSegment(start: $0.start + offset, end: min($0.end + offset, chunkEnd), text: $0.text)
        })
        if merged.isEmpty { return [] }
        var texts = merged.map(\.text)
        if translate {
            do {
                texts = try await translator.translate(texts)
            } catch {
                warning = "अनुवाद नहीं हो पाया (\(error.localizedDescription)) — मूल भाषा में बोल रहा हूँ।"
            }
        }
        if target == .hi && hinglish {
            texts = zip(texts, merged).map { Hinglish.shared.convert($0.0, english: sourceIsEnglish ? $0.1.text : nil) }
        }
        let sr = Double(AudioExtractor.sampleRate)
        let lines = merged.enumerated().map { i, s in
            DubLine(id: startID + i, start: s.start, end: s.end, source: s.text, text: texts[i],
                    pitch: perChar ? AudioExtractor.medianPitch(samples, from: Int(s.start * sr), to: Int(s.end * sr)) : nil)
        }.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        engine.append(lines)
        return lines
    }
}

// MARK: - Headless VLC Audio Extractor (Fallback for MKV/AVI/FLV/WMV without subtitles)

@MainActor
final class VLCAudioExtractor {
    private var worker: VLCMediaPlayer?
    private var cancelled = false

    func cancel() {
        cancelled = true
        worker?.stop()
        worker = nil
    }

    func extract16kMono(url: URL) async throws -> [Float] {
        // 1. Try hardware AVAssetReader first (works for .ts, .mpg, .3gp, and supported audio containers)
        if let native = try? await AudioExtractor.extract16kMono(url: url), !native.isEmpty {
            return native
        }
        if cancelled || Task.isCancelled { throw CancellationError() }

        // 2. Transcode audio stream via headless MobileVLCKit into 16 kHz mono WAV
        let tmp = FileManager.default.temporaryDirectory
        let wavURL = tmp.appendingPathComponent("vd_vlc_\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: wavURL) }

        let okWav = try await runSout(
            input: url,
            output: wavURL,
            sout: "#transcode{vcodec=none,acodec=s16l,channels=1,samplerate=16000}:standard{access=file,mux=wav,dst=\(wavURL.path)}"
        )
        if okWav, let samples = try? await Self.readPCM16Wav(url: wavURL), !samples.isEmpty {
            return samples
        }
        if cancelled || Task.isCancelled { throw CancellationError() }

        // 3. Secondary container fallback: AAC in MPEG-TS -> AVAssetReader
        let tsURL = tmp.appendingPathComponent("vd_vlc_\(UUID().uuidString).ts")
        defer { try? FileManager.default.removeItem(at: tsURL) }

        let okTS = try await runSout(
            input: url,
            output: tsURL,
            sout: "#transcode{vcodec=none,acodec=mp4a,ab=96,channels=1,samplerate=16000}:file{dst=\(tsURL.path),mux=ts}"
        )
        if okTS, let samples = try? await AudioExtractor.extract16kMono(url: tsURL), !samples.isEmpty {
            return samples
        }
        if cancelled || Task.isCancelled { throw CancellationError() }

        // 4. Tertiary container fallback: AAC in MP4 -> AVAssetReader
        let m4aURL = tmp.appendingPathComponent("vd_vlc_\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: m4aURL) }

        let okM4A = try await runSout(
            input: url,
            output: m4aURL,
            sout: "#transcode{vcodec=none,acodec=mp4a,ab=96,channels=1,samplerate=16000}:standard{access=file,mux=mp4,dst=\(m4aURL.path)}"
        )
        if okM4A {
            return try await AudioExtractor.extract16kMono(url: m4aURL)
        }
        throw VDError.noAudio
    }

    private func runSout(input: URL, output: URL, sout: String) async throws -> Bool {
        try? FileManager.default.removeItem(at: output)
        let media = VLCMedia(url: input)
        media.addOption(":no-video")
        media.addOption(":no-sout-video")
        media.addOption(":no-spu")
        media.addOption(":sout=\(sout)")

        let p = VLCMediaPlayer()
        p.media = media
        self.worker = p
        defer {
            p.stop()
            if self.worker === p { self.worker = nil }
        }

        _ = p.play()

        var ticks = 0
        var lastBytes: Int = 0
        var stagnantTicks = 0
        var sawActive = false

        while !cancelled && !Task.isCancelled {
            try await Task.sleep(nanoseconds: 250_000_000)
            ticks += 1
            let st = p.state
            if st == .playing || st == .buffering || st == .opening { sawActive = true }

            let sz = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int) ?? 0
            if sz > lastBytes {
                lastBytes = sz
                stagnantTicks = 0
            } else {
                stagnantTicks += 1
            }

            if st == .ended {
                p.stop()
                try? await Task.sleep(nanoseconds: 150_000_000)
                return sz > 128
            }
            if st == .error {
                p.stop()
                try? await Task.sleep(nanoseconds: 150_000_000)
                return sz > 4096
            }
            if st == .stopped && (sawActive || ticks > 8) {
                try? await Task.sleep(nanoseconds: 100_000_000)
                return sz > 128
            }
            if ticks >= 24 && sz <= 44 {
                p.stop()
                return false
            }
            if sz > 4096 && stagnantTicks >= 32 && !p.isPlaying {
                p.stop()
                try? await Task.sleep(nanoseconds: 150_000_000)
                return true
            }
        }
        throw CancellationError()
    }

    private nonisolated static func readPCM16Wav(url: URL) async throws -> [Float] {
        try await Task.detached(priority: .userInitiated) {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count > 44 else { return [] }
            var pcmOffset = 44
            if data.count >= 12,
               String(data: data[0..<4], encoding: .ascii) == "RIFF" {
                var off = 12
                while off + 8 <= min(data.count, 4096) {
                    let id = String(data: data[off..<(off + 4)], encoding: .ascii) ?? ""
                    let chunkLen = Int(UInt32(data[off + 4])
                        | (UInt32(data[off + 5]) << 8)
                        | (UInt32(data[off + 6]) << 16)
                        | (UInt32(data[off + 7]) << 24))
                    if id == "data" {
                        pcmOffset = off + 8
                        break
                    }
                    off += 8 + max(0, chunkLen) + (chunkLen % 2)
                }
            }
            guard pcmOffset < data.count else { return [] }
            let sampleCount = (data.count - pcmOffset) / 2
            guard sampleCount > 0 else { return [] }
            var out = [Float](repeating: 0, count: sampleCount)
            data.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                let inv: Float = 1.0 / 32768.0
                for i in 0..<sampleCount {
                    let bIdx = pcmOffset + i * 2
                    let lo = UInt16(bytes[bIdx])
                    let hi = UInt16(bytes[bIdx + 1])
                    let sample = Int16(bitPattern: lo | (hi << 8))
                    out[i] = Float(sample) * inv
                }
            }
            return out
        }.value
    }
}
