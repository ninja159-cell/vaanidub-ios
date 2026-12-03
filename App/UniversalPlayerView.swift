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
        Group {
            if !forceVLC && MediaFormat.usesNativeAVPlayer(url) {
                LocalPlayerView(url: url, onSwitchToVLC: { forceVLC = true })
                    .id(url)
            } else {
                VLCPlayerScreen(url: url)
                    .id(url)
            }
        }
        .onChange(of: url) { _, _ in
            forceVLC = false
        }
    }
}

// MARK: - VLC Player Screen + Gestures + Lock + 3-Source Dub + Full Orb

struct VLCPlayerScreen: View {
    @EnvironmentObject var state: AppState
    @StateObject private var session: VLCDubSession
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
                captionMode: state.captionMode,
                activeSource: session.activeSource
            )

            List {
                if session.showScreenHint {
                    ScreenSubtitlesHintPill(
                        onSwitch: { session.selectSource(.screenOCR, state: state) },
                        onDismiss: { session.dismissScreenHint() }
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }

                Section("सबटाइटल और OCR") {
                    if let lang = session.sourceLanguage {
                        LabeledContent("वीडियो की भाषा", value: LangUtil.displayName(lang))
                            .listRowBackground(Theme.card)
                    }

                    if session.activeSource != .none {
                        LabeledContent("सक्रिय स्रोत", value: session.activeSource.shortName)
                            .listRowBackground(Theme.card)
                    }

                    Picker("सबटाइटल स्रोत", selection: Binding(
                        get: { session.sourceChoice },
                        set: { newChoice in
                            guard newChoice != session.sourceChoice else { return }
                            session.selectSource(newChoice, state: state)
                        }
                    )) {
                        ForEach(SubtitleSourceChoice.allCases) { opt in
                            Text(opt.title).tag(opt)
                        }
                    }
                    .listRowBackground(Theme.card)

                    if session.availableTracks.count > 1 {
                        Picker("सबटाइटल ट्रैक", selection: Binding(
                            get: { session.selectedTrackID ?? session.availableTracks.first?.id ?? "" },
                            set: { newID in
                                guard newID != session.selectedTrackID else { return }
                                session.selectTrack(newID, state: state)
                            }
                        )) {
                            ForEach(session.availableTracks) { tr in
                                Text(tr.title).tag(tr.id)
                            }
                        }
                        .listRowBackground(Theme.card)
                    }

                    Picker("OCR भाषा", selection: Binding(
                        get: { state.ocrLanguage },
                        set: { newLang in
                            guard newLang != state.ocrLanguage else { return }
                            session.selectOCRLanguage(newLang, state: state)
                        }
                    )) {
                        ForEach(OCRLanguageOption.allCases) { l in
                            Text(l.title).tag(l)
                        }
                    }
                    .listRowBackground(Theme.card)
                }

                Section("डब और प्लेबैक") {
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

                    Picker("कैप्शन मोड", selection: $state.captionMode) {
                        ForEach(CaptionDisplayMode.allCases) { m in
                            Text(m.title).tag(m)
                        }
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

                    HStack {
                        Text("समय अंतर")
                        Slider(
                            value: Binding(
                                get: { state.dubOffset },
                                set: { session.setDubOffset(($0 * 10.0).rounded() / 10.0, state: state) }
                            ),
                            in: -1.0...1.0,
                            step: 0.1
                        )
                        .tint(Theme.accent)
                        Text(String(format: "%+.1fs", state.dubOffset))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .frame(width: 48, alignment: .trailing)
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
                }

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

                LiveCaptionOverlay(
                    engine: session.engine,
                    mode: state.captionMode,
                    dubEnabled: session.dubEnabled,
                    bottomPadding: (showControls && !isLocked) ? 78 : 26
                )

                if !isLocked {
                    FullscreenAssistantOrb(
                        controlsVisible: true,
                        panelOpen: $orbPanelOpen,
                        sourceChoice: session.sourceChoice,
                        activeSource: session.activeSource,
                        availableTracks: session.availableTracks,
                        selectedTrackID: session.selectedTrackID,
                        supportsWhisper: true,
                        showScreenHint: session.showScreenHint,
                        onSelectSource: { session.selectSource($0, state: state) },
                        onSelectTrack: { session.selectTrack($0, state: state) },
                        onDismissScreenHint: { session.dismissScreenHint() },
                        onSelectOCRLanguage: { session.selectOCRLanguage($0, state: state) },
                        dubEnabled: session.dubEnabled,
                        onToggleDub: { session.setDubEnabled($0, state: state) },
                        dubLanguage: state.target,
                        onSelectLanguage: { newLang in
                            state.target = newLang
                            session.restart(state: state)
                        },
                        onSelectVoice: { session.selectVoice($0, state: state) },
                        captionMode: state.captionMode,
                        onSelectCaptionMode: { state.captionMode = $0 },
                        origVolume: state.origVolume,
                        onChangeOrigVolume: { session.setOriginalVolume($0, state: state) },
                        dubOffset: state.dubOffset,
                        onChangeDubOffset: { session.setDubOffset($0, state: state) },
                        playbackSpeed: session.userSpeed,
                        onSelectSpeed: { session.setUserSpeed($0) },
                        statusText: !session.displayStatus.isEmpty
                            ? session.displayStatus
                            : (session.dubEnabled ? "डब चालू · \(state.target.hindiName)" : "डब बंद"),
                        onCloseFullScreen: {
                            orbPanelOpen = false
                            isFullScreen = false
                        },
                        onInteract: { scheduleHideControls() }
                    )
                }
            }
            .keepScreenAwake()
        }
        .onChange(of: orbPanelOpen) { _, open in
            if !open { scheduleHideControls() }
        }
        .onChange(of: isFullScreen) { _, fs in
            OrientationHelper.setFullScreen(fs)
            session.engine.handleAudioSessionOrEngineRecovered()
        }
        .onAppear {
            session.start(state: state)
            let savedSpeed = Float(AppState.savedVideoSpeed)
            if abs(savedSpeed - 1) > 0.01 { session.setUserSpeed(savedSpeed) }
            scheduleHideControls()
        }
        .onDisappear {
            guard !isFullScreen else { return }
            hideTask?.cancel()
            hideTask = nil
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
                sourceChoice: session.sourceChoice,
                activeSource: session.activeSource,
                availableTracks: session.availableTracks,
                selectedTrackID: session.selectedTrackID,
                ocrLanguage: state.ocrLanguage,
                showScreenHint: session.showScreenHint,
                onSelectSource: { session.selectSource($0, state: state) },
                onSelectTrack: { session.selectTrack($0, state: state) },
                onSelectOCRLanguage: { session.selectOCRLanguage($0, state: state) },
                onDismissScreenHint: { session.dismissScreenHint() },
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

// MARK: - UIKit Video Drawable Surface (with Pinch Fit/Fill + Hidden Pre-Scan Drawable)

struct VLCVideoSurface: UIViewRepresentable {
    @ObservedObject var session: VLCDubSession
    let isFullScreenSurface: Bool
    let isZoomFill: Bool

    final class ContainerView: UIView {
        let probeDrawable = UIView()
        let drawable = UIView()
        var zoomFill = false
        var naturalVideoSize: CGSize = .zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
            clipsToBounds = true
            isUserInteractionEnabled = false

            // Background vout target used by seekable ahead-of-playback VLC OCR pre-scanner (invisible behind drawable)
            probeDrawable.backgroundColor = .black
            probeDrawable.alpha = 0.01
            probeDrawable.isUserInteractionEnabled = false
            addSubview(probeDrawable)

            drawable.backgroundColor = .black
            drawable.isUserInteractionEnabled = false
            addSubview(drawable)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            probeDrawable.frame = CGRect(x: 0, y: 0, width: max(320, bounds.width), height: max(180, bounds.height))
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
            session.attachFullScreenView(v.drawable, probeView: v.probeDrawable)
        } else {
            session.attachInlineView(v.drawable, probeView: v.probeDrawable)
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

// MARK: - VLC Playback + 3-Source Dub Pipeline (Text > On-Screen PGS/Hardsub OCR > Whisper)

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

    // Source selection, track picker & screen-subtitles hint
    @Published var sourceChoice: SubtitleSourceChoice = .auto
    @Published var activeSource: ActiveSubtitleSource = .none
    @Published var availableTracks: [SubtitleTrackOption] = []
    @Published var selectedTrackID: String? = nil
    @Published var screenSubtitlesAlsoFound = false
    @Published var screenHintDismissed = false

    @Published var audioTracks: [TrackItem] = []
    @Published var selectedAudioTrack: Int = -1
    @Published var subtitleTracks: [TrackItem] = []
    @Published var selectedSubtitleTrack: Int = -1

    var showScreenHint: Bool {
        screenSubtitlesAlsoFound && !screenHintDismissed && activeSource == .textSubtitles
    }

    private weak var inlineView: UIView?
    private weak var fullScreenView: UIView?
    private weak var inlineProbeView: UIView?
    private weak var fullScreenProbeView: UIView?
    private var dismantleObserver: NSObjectProtocol?

    private var tickTimer: Timer?
    private var fadeTimer: Timer?
    private var work: Task<Void, Never>?
    private var screenProbeTask: Task<Void, Never>?
    private var liveOCRTask: Task<Void, Never>?
    private var audioExtractor: VLCAudioExtractor?
    private var scannerPlayer: VLCMediaPlayer?
    private var ocrAnchor = OCRScanAnchor()
    private var liveOCREmitter = LiveOCREmitter()
    private var pipelineGen = 0

    // Streaming OCR state (MainActor-isolated)
    private var ocrTranslationReady = false
    private var ocrNeedTranslate = false
    private var ocrDetectedSrcLang: String? = nil
    private var ocrNextLineID = 0
    private var ocrAllBuiltLines: [DubLine] = []
    private var ocrHinglish = true
    private var usingLiveOCR = false
    private var hasImageSubtitleTracks = false

    private var target: DubLanguage = .hi
    private var ocrLanguage: OCRLanguageOption = .auto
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
                    self.fullScreenProbeView = nil
                    if let iv = self.inlineView { self.player.drawable = iv }
                    if let sp = self.scannerPlayer, let pv = self.inlineProbeView { sp.drawable = pv }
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

    private var activeDrawableView: UIView? {
        fullScreenView ?? inlineView
    }

    private var activeProbeView: UIView? {
        fullScreenProbeView ?? inlineProbeView
    }

    func attachInlineView(_ v: UIView, probeView: UIView) {
        inlineView = v
        inlineProbeView = probeView
        if fullScreenView == nil {
            player.drawable = v
            scannerPlayer?.drawable = probeView
        }
    }

    func attachFullScreenView(_ v: UIView, probeView: UIView) {
        fullScreenView = v
        fullScreenProbeView = probeView
        player.drawable = v
        scannerPlayer?.drawable = probeView
    }

    // MARK: - Lifecycle & Control Actions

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

        _ = player.play()
        applyVolumeImmediate(dubEnabled ? 0.0 : 1.0)

        startTickTimer()
        launchDubPipeline(state: state)
    }

    private func configureEngine(state: AppState) {
        target = state.target
        ocrLanguage = state.ocrLanguage
        VoiceLibrary.warmUp(state.voiceIDs[state.target.rawValue], for: state.target)
        engine.language = state.target
        engine.voiceMode = state.voiceMode
        engine.originalLevel = Float(state.origVolume)
        engine.autoSlow = state.autoSlow
        engine.preferredVoiceID = state.voiceIDs[state.target.rawValue].flatMap { $0.isEmpty ? nil : $0 }
        engine.userSpeed = userSpeed
        engine.timingOffset = state.dubOffset
    }

    private func stopScannerAndLiveOCR() {
        screenProbeTask?.cancel()
        screenProbeTask = nil
        liveOCRTask?.cancel()
        liveOCRTask = nil
        scannerPlayer?.stop()
        scannerPlayer?.drawable = nil
        scannerPlayer = nil
        usingLiveOCR = false
    }

    private func launchDubPipeline(state: AppState) {
        pipelineGen += 1
        let gen = pipelineGen
        work?.cancel()
        stopScannerAndLiveOCR()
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
        let ocrLang = state.ocrLanguage
        let chosenSource = sourceChoice
        let chosenTrack = selectedTrackID
        ocrAnchor = OCRScanAnchor()
        work = Task { [weak self] in
            await self?.pipeline(
                gen: gen,
                model: model,
                hinglish: hinglish,
                perChar: perChar,
                ocrLang: ocrLang,
                sourceChoice: chosenSource,
                trackID: chosenTrack
            )
        }
    }

    func restart(state: AppState) {
        let keepTime = currentTime
        pipelineGen += 1
        work?.cancel(); work = nil
        stopScannerAndLiveOCR()
        audioExtractor?.cancel(); audioExtractor = nil
        engine.stop()
        engine.setLines([])
        usingCaptions = false
        activeSource = .none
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

    func selectSource(_ choice: SubtitleSourceChoice, state: AppState) {
        sourceChoice = choice
        if choice == .screenOCR { screenHintDismissed = true }
        restart(state: state)
    }

    func selectTrack(_ trackID: String, state: AppState) {
        selectedTrackID = trackID
        sourceChoice = .textSubtitles
        restart(state: state)
    }

    func selectOCRLanguage(_ lang: OCRLanguageOption, state: AppState) {
        state.ocrLanguage = lang
        ocrLanguage = lang
        if activeSource == .screenOCR || sourceChoice == .screenOCR {
            restart(state: state)
        }
    }

    func selectVoice(_ voiceID: String, state: AppState) {
        state.voiceIDs[state.target.rawValue] = voiceID
        VoiceLibrary.warmUp(voiceID, for: state.target)
        engine.preferredVoiceID = voiceID.isEmpty ? nil : voiceID
    }

    func setOriginalVolume(_ vol: Double, state: AppState) {
        state.origVolume = vol
        engine.originalLevel = Float(vol)
    }

    func setDubOffset(_ offset: Double, state: AppState) {
        state.dubOffset = offset
        engine.timingOffset = offset
    }

    func dismissScreenHint() {
        screenHintDismissed = true
    }

    func setDubEnabled(_ enabled: Bool, state: AppState) {
        dubEnabled = enabled
        if !enabled {
            waiting = false
            gatedPauseApplied = false
            pipelineGen += 1
            work?.cancel(); work = nil
            stopScannerAndLiveOCR()
            audioExtractor?.cancel(); audioExtractor = nil
            engine.stop()
            applyVolumeImmediate(1.0)
            currentRate = 1.0
            applyEffectiveRate()
            if !userPaused && !player.isPlaying {
                _ = player.play()
            }
        } else if engine.lines.isEmpty && !usingLiveOCR {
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

    private func applyEffectiveRate() {
        let targetRate = max(0.25, min(3.0, currentRate * userSpeed))
        if abs(player.rate - targetRate) > 0.01 {
            player.rate = targetRate
        }
    }

    func close() {
        WatchProgressStore.shared.record(url: url, position: currentTime, duration: duration, force: true)
        pipelineGen += 1
        work?.cancel(); work = nil
        stopScannerAndLiveOCR()
        audioExtractor?.cancel(); audioExtractor = nil
        tickTimer?.invalidate(); tickTimer = nil
        fadeTimer?.invalidate(); fadeTimer = nil
        if let dismantleObserver { NotificationCenter.default.removeObserver(dismantleObserver) }
        dismantleObserver = nil
        engine.playback = nil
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
        if activeSource == .screenOCR {
            let anchor = ocrAnchor
            let emitter = liveOCREmitter
            Task {
                await anchor.requestSeek(targetSec)
                await emitter.reset()
            }
        }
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
        if usingLiveOCR { return true }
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
            if let targetSec = seekGuardTarget, CFAbsoluteTimeGetCurrent() < seekGuardUntil {
                if abs(reported - targetSec) < 2.0 {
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

        if activeSource == .screenOCR && !finished {
            let anchor = ocrAnchor
            let curT = currentTime
            Task { await anchor.updatePlayhead(curT) }
        }

        refreshTracksIfNeeded()

        if dubEnabled {
            let needTranscriptWait = !finished && !usingLiveOCR && currentTime > processedUntil - 0.5
            let firstReady = engine.isFirstUpcomingLineReady(at: currentTime)

            if needTranscriptWait {
                waiting = true
                if playingNow { player.pause(); gatedPauseApplied = true }
            } else if waiting {
                if isPlaybackUngated(at: currentTime) {
                    waiting = false
                    gatedPauseApplied = false
                    if !engine.isSpeakingNow { applyVolumeImmediate(1.0) }
                    if !userPaused && !player.isPlaying {
                        _ = player.play()
                        applyEffectiveRate()
                    }
                } else if playingNow && !gatedPauseApplied {
                    player.pause()
                    gatedPauseApplied = true
                }
            } else if !usingLiveOCR, !firstReady,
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

    /// Ensures a visible VLC subtitle track is enabled for PGS/VobSub image-subtitle OCR.
    private func enableFirstNonDisabledSubtitleTrack() {
        refreshTracksIfNeeded()
        if selectedSubtitleTrack >= 0 { return }
        if let firstActive = subtitleTracks.first(where: { $0.index >= 0 }) {
            selectSubtitleTrack(firstActive.index)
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
                if self.fadeStep >= 6 {
                    tm.invalidate()
                    if self.fadeTimer === tm { self.fadeTimer = nil }
                }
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

    // MARK: - 3-Source Pipeline (1: Text Subs > 2: PGS/Hardsub OCR > 3: Whisper)

    private func pipeline(
        gen: Int,
        model: String,
        hinglish: Bool,
        perChar: Bool,
        ocrLang: OCRLanguageOption,
        sourceChoice: SubtitleSourceChoice,
        trackID: String?
    ) async {
        do {
            status = "डब तैयार हो रहा है…"
            let catalog = await SubtitleExtractor.discoverTracks(for: url)
            guard gen == pipelineGen, !Task.isCancelled else { return }
            availableTracks = catalog.textTracks
            hasImageSubtitleTracks = catalog.hasImageSubtitles

            switch sourceChoice {
            case .textSubtitles:
                if let extracted = await SubtitleExtractor.extract(for: url, preferredLang: target.rawValue, trackID: trackID),
                   !extracted.cues.isEmpty {
                    guard gen == pipelineGen, !Task.isCancelled else { return }
                    activeSource = .textSubtitles
                    selectedTrackID = extracted.trackID
                    // Disable VLC's built-in text sub renderer so soft ASS never fools burned-in sub probes
                    selectSubtitleTrack(-1)
                    launchBackgroundVLCScreenProbe(gen: gen, ocrLang: ocrLang, hasImageTracks: catalog.hasImageSubtitles)
                    try await runSubtitleDub(gen: gen, extracted: extracted, hinglish: hinglish)
                    return
                }
                guard gen == pipelineGen else { return }
                warning = "इस वीडियो में टेक्स्ट सबटाइटल नहीं मिले — 'स्क्रीन पर लिखे सबटाइटल' या 'आवाज़ से (Whisper)' चुनें।"
                status = ""
                finished = true
                waiting = false
                return

            case .screenOCR:
                try await runVLCScreenOCRDub(gen: gen, ocrLang: ocrLang, hinglish: hinglish, hasImageTracks: catalog.hasImageSubtitles)
                return

            case .whisper:
                try await runWhisperDub(gen: gen, model: model, hinglish: hinglish, perChar: perChar)
                return

            case .auto:
                // Priority 1: Sidecar or MKV S_TEXT/* tracks
                if let extracted = await SubtitleExtractor.extract(for: url, preferredLang: target.rawValue, trackID: trackID),
                   !extracted.cues.isEmpty {
                    guard gen == pipelineGen, !Task.isCancelled else { return }
                    activeSource = .textSubtitles
                    selectedTrackID = extracted.trackID
                    selectSubtitleTrack(-1)
                    launchBackgroundVLCScreenProbe(gen: gen, ocrLang: ocrLang, hasImageTracks: catalog.hasImageSubtitles)
                    try await runSubtitleDub(gen: gen, extracted: extracted, hinglish: hinglish)
                    return
                }
                guard gen == pipelineGen, !Task.isCancelled else { return }

                // Priority 2: On-screen subtitles — PGS/VobSub image tracks, cached OCR, or probed hardsubs
                if catalog.hasImageSubtitles || OCRCache.load(url: url, ocrLanguage: ocrLang) != nil {
                    screenSubtitlesAlsoFound = true
                    try await runVLCScreenOCRDub(gen: gen, ocrLang: ocrLang, hinglish: hinglish, hasImageTracks: catalog.hasImageSubtitles)
                    return
                }
                if MediaFormat.usesNativeAVPlayer(url) {
                    status = "स्क्रीन पर लिखे सबटाइटल खोज रहा हूँ…"
                    let found = await LocalAssetOCRScanner.probe(url: url, ocrLanguage: ocrLang)
                    guard gen == pipelineGen, !Task.isCancelled else { return }
                    if found {
                        screenSubtitlesAlsoFound = true
                        try await runVLCScreenOCRDub(gen: gen, ocrLang: ocrLang, hinglish: hinglish, hasImageTracks: false)
                        return
                    }
                } else {
                    status = "स्क्रीन पर लिखे सबटाइटल खोज रहा हूँ…"
                    let foundHardsub = await quickProbeVLCHardsubs(gen: gen, ocrLang: ocrLang)
                    guard gen == pipelineGen, !Task.isCancelled else { return }
                    if foundHardsub {
                        screenSubtitlesAlsoFound = true
                        try await runVLCScreenOCRDub(gen: gen, ocrLang: ocrLang, hinglish: hinglish, hasImageTracks: false)
                        return
                    }
                }

                // Priority 3: Whisper speech recognition
                try await runWhisperDub(gen: gen, model: model, hinglish: hinglish, perChar: perChar)
            }
        } catch is CancellationError {
            return
        } catch {
            guard gen == pipelineGen else { return }
            self.warning = error.localizedDescription
            status = ""
            finished = true
        }
    }

    // MARK: - Source 1: Text Subtitles (ASS/SRT/VTT/MKV)

    private func runSubtitleDub(gen: Int, extracted: ExtractedSubtitles, hinglish: Bool) async throws {
        usingCaptions = true
        let cacheKey = "text-\(extracted.trackID.hashValue)"
        if let cached = DubCache.load(video: url, target: target, sourceKey: cacheKey) {
            sourceLanguage = cached.language
            engine.setLines(cached.lines)
            processedUntil = max(duration, cached.lines.last?.end ?? 0) + 1
            finished = true
            status = ""
            return
        }

        let sample = extracted.cues.first(where: { $0.speakable })?.text
        let src = extracted.language ?? sample.map { LangUtil.infer(fromText: $0) } ?? "en"
        sourceLanguage = src
        let needTranslate: Bool
        if LangUtil.same(src, target.rawValue) {
            needTranslate = false
        } else {
            needTranslate = await translator.prepare(source: LangUtil.appleLanguage(fromWhisper: src, sampleText: sample), target: target.localeLanguage)
            if !needTranslate {
                warning = "इस सबटाइटल भाषा का अनुवाद उपलब्ध नहीं है — मूल सबटाइटल बोल रहा हूँ।"
            }
        }

        status = "डब तैयार हो रहा है…"
        let cues = extracted.cues
        let srcIsEn = LangUtil.same(src, "en")
        var allLines: [DubLine] = []
        var idx = 0

        if initialStartOffset > 30,
           let resumeIdx = cues.firstIndex(where: { $0.end >= initialStartOffset }),
           resumeIdx > 15 {
            let firstUpper = min(cues.count, resumeIdx + 15)
            let prioritySlice = Array(cues[resumeIdx..<firstUpper])
            let priorityBuilt = await buildLinesFromCues(prioritySlice, baseID: resumeIdx, needTranslate: needTranslate, srcIsEnglish: srcIsEn, hinglish: hinglish)
            guard gen == pipelineGen, !Task.isCancelled else { return }
            engine.append(priorityBuilt)
            processedUntil = prioritySlice.last?.end ?? initialStartOffset + 20
        }

        while idx < cues.count {
            if Task.isCancelled || gen != pipelineGen { return }
            let batchSize = idx == 0 ? 15 : 40
            let upper = min(cues.count, idx + batchSize)
            let slice = Array(cues[idx..<upper])
            let built = await buildLinesFromCues(slice, baseID: idx, needTranslate: needTranslate, srcIsEnglish: srcIsEn, hinglish: hinglish)
            guard gen == pipelineGen, !Task.isCancelled else { return }

            let existingIDs = Set(engine.lines.map(\.id))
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
        DubCache.save(video: url, target: target, sourceKey: cacheKey, language: src, lines: allLines)
    }

    private func buildLinesFromCues(
        _ slice: [SubtitleCue],
        baseID: Int,
        needTranslate: Bool,
        srcIsEnglish: Bool,
        hinglish: Bool
    ) async -> [DubLine] {
        let speakableIndices = slice.indices.filter { slice[$0].speakable && !slice[$0].text.isEmpty }
        var translatedByOffset: [Int: String] = [:]

        if !speakableIndices.isEmpty {
            var texts = speakableIndices.map { slice[$0].text }
            if needTranslate {
                do {
                    texts = try await translator.translate(texts)
                } catch {
                    warning = "अनुवाद नहीं हो पाया — मूल सबटाइटल बोल रहा हूँ।"
                }
            }
            if target == .hi && hinglish {
                let batch = speakableIndices.enumerated().map { pos, sliceIdx -> (hindi: String, english: String?) in
                    let raw = pos < texts.count ? texts[pos] : slice[sliceIdx].text
                    return (raw, srcIsEnglish ? slice[sliceIdx].text : nil)
                }
                texts = await Hinglish.shared.convertBatch(batch)
            }
            for (pos, sliceIdx) in speakableIndices.enumerated() {
                let out = pos < texts.count ? texts[pos] : slice[sliceIdx].text
                translatedByOffset[sliceIdx] = out.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        var built: [DubLine] = []
        for (offset, cue) in slice.enumerated() {
            if cue.speakable {
                let finalText = translatedByOffset[offset] ?? cue.text
                if !finalText.isEmpty {
                    built.append(DubLine(
                        id: baseID + offset,
                        start: cue.start,
                        end: cue.end,
                        source: cue.displayText,
                        text: finalText,
                        pitch: nil,
                        speakable: true
                    ))
                }
            } else if !cue.displayText.isEmpty {
                built.append(DubLine(
                    id: baseID + offset,
                    start: cue.start,
                    end: cue.end,
                    source: cue.displayText,
                    text: cue.displayText,
                    pitch: nil,
                    speakable: false
                ))
            }
        }
        return built
    }

    // MARK: - Source 2: VLC On-Screen OCR (PGS/VobSub + Hardsub MKV)

    /// Background probe when Source 1 is active: detects burned-in hardsubs or PGS/VobSub tracks
    /// while VLC's own soft-sub renderer is disabled (so soft ASS never causes false positives).
    private func launchBackgroundVLCScreenProbe(gen: Int, ocrLang: OCRLanguageOption, hasImageTracks: Bool) {
        screenProbeTask?.cancel()
        screenSubtitlesAlsoFound = false
        if hasImageTracks {
            screenSubtitlesAlsoFound = true
            return
        }
        screenProbeTask = Task { [weak self] in
            guard let self else { return }
            if MediaFormat.usesNativeAVPlayer(self.url) {
                let found = await LocalAssetOCRScanner.probe(url: self.url, ocrLanguage: ocrLang)
                guard !Task.isCancelled, gen == self.pipelineGen else { return }
                if found { self.screenSubtitlesAlsoFound = true }
                return
            }
            // Wait briefly for main VLC playback with soft subs disabled, then sample up to 6 frames
            var hits = 0
            for _ in 0..<8 {
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                guard !Task.isCancelled, gen == self.pipelineGen else { return }
                guard self.player.isPlaying, self.selectedSubtitleTrack == -1 else { continue }
                if let cg = await self.captureFrameFromMainPlayer() {
                    let found = await Task.detached(priority: .utility) {
                        Self.frameHasPlausibleSubtitle(cg, ocrLang: ocrLang)
                    }.value
                    guard !Task.isCancelled, gen == self.pipelineGen else { return }
                    if found {
                        hits += 1
                        if hits >= 2 {
                            self.screenSubtitlesAlsoFound = true
                            return
                        }
                    }
                }
            }
        }
    }

    /// Quick startup probe in Auto mode for MKV/AVI without text or PGS tracks (detects burned-in hardsubs).
    private func quickProbeVLCHardsubs(gen: Int, ocrLang: OCRLanguageOption) async -> Bool {
        // 1. If file duration is known and probeView is ready, sample 5 timestamps across the video so
        //    hardsubs that begin after a few seconds of intro are still detected reliably in Auto mode.
        if duration > 3.0, let probeView = activeProbeView {
            let media = VLCMedia(url: url)
            media.addOption(":no-audio")
            media.addOption(":no-spu")
            let sp = VLCMediaPlayer()
            sp.media = media
            sp.drawable = probeView
            self.scannerPlayer = sp
            defer {
                sp.stop()
                sp.drawable = nil
                if self.scannerPlayer === sp { self.scannerPlayer = nil }
            }
            _ = sp.play()
            var opened = false
            for _ in 0..<8 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard gen == pipelineGen, !Task.isCancelled else { return false }
                if sp.isPlaying || sp.state == .playing || sp.state == .paused {
                    opened = true
                    break
                }
            }
            if opened && sp.isSeekable {
                sp.pause()
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vd_vlc_probe_\(UUID().uuidString).png")
                defer { try? FileManager.default.removeItem(at: tmp) }
                let cap = max(1.0, duration - 0.5)
                let probeSec: [Double] = [
                    min(cap, max(1.0, duration * 0.08)),
                    min(cap, max(3.0, duration * 0.22)),
                    min(cap, max(6.0, duration * 0.42)),
                    min(cap, max(12.0, duration * 0.62)),
                    min(cap, max(20.0, duration * 0.80))
                ]
                var hits = 0
                var snapFails = 0
                for sec in probeSec {
                    guard gen == pipelineGen, !Task.isCancelled else { return false }
                    sp.time = VLCTime(int: Int32(clamping: Int(sec * 1000)))
                    try? await Task.sleep(nanoseconds: 90_000_000)
                    guard gen == pipelineGen, !Task.isCancelled else { return false }
                    if let cg = await takeVLCSnapshot(player: sp, fileURL: tmp, timeoutMs: 220) {
                        snapFails = 0
                        let found = await Task.detached(priority: .utility) { () -> Bool in
                            Self.frameHasPlausibleSubtitle(cg, ocrLang: ocrLang)
                        }.value
                        if found {
                            hits += 1
                            if hits >= 2 || (duration < 25.0 && hits >= 1) { return true }
                        }
                    } else {
                        snapFails += 1
                        if snapFails >= 2 { break }
                    }
                }
                if hits >= 1 && duration < 25.0 { return true }
            }
        }

        // 2. Fallback: sample initial frames from the main player
        for _ in 0..<4 {
            guard gen == pipelineGen, !Task.isCancelled else { return false }
            if let cg = await captureFrameFromMainPlayer() {
                let found = await Task.detached(priority: .utility) { () -> Bool in
                    Self.frameHasPlausibleSubtitle(cg, ocrLang: ocrLang)
                }.value
                if found { return true }
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return false
    }

    private nonisolated static func frameHasPlausibleSubtitle(_ cg: CGImage, ocrLang: OCRLanguageOption) -> Bool {
        guard let band = VisionOCR.cropBand(from: cg, topFraction: 0.70, heightFraction: 0.30),
              let (rgba, bw, bh) = VisionOCR.extractRGBA(from: band) else { return false }
        var mask = OCRCore.buildTextMask(rgba: rgba, width: bw, height: bh, frameHeight: cg.height, mode: .outlined)
        OCRCore.cleanMaskRows(&mask, minRowPixels: max(6, bw / 130), minLineH: max(6, bh / 35))
        guard mask.count >= max(32, (bw * bh) / 4200),
              let ocrImg = OCRCore.maskToOcrCGImage(mask, rgba: rgba) else { return false }
        if let res = VisionOCR.recognize(cgImage: ocrImg, language: ocrLang, detectedLanguage: nil, quality: .accurate) {
            let words = res.text.split(whereSeparator: { $0.isWhitespace }).count
            return words >= 2 || OCRCore.containsCJK(res.text)
        }
        return false
    }

    private func runVLCScreenOCRDub(
        gen: Int,
        ocrLang: OCRLanguageOption,
        hinglish: Bool,
        hasImageTracks: Bool
    ) async throws {
        activeSource = .screenOCR
        usingCaptions = true
        let cacheKey = "ocr-\(ocrLang.rawValue)"

        if hasImageTracks {
            enableFirstNonDisabledSubtitleTrack()
        }

        // 1. Instant cache hit (dubbed lines)
        if let cachedDub = DubCache.load(video: url, target: target, sourceKey: cacheKey) {
            sourceLanguage = cachedDub.language
            engine.setLines(cachedDub.lines)
            processedUntil = max(duration, cachedDub.lines.last?.end ?? 0) + 1
            finished = true
            status = ""
            return
        }

        // 2. Fast cache hit (Vision OCR cues in Application Support)
        if let cachedOCR = OCRCache.load(url: url, ocrLanguage: ocrLang), !cachedOCR.cues.isEmpty {
            let subCues = cachedOCR.cues.compactMap { cue -> SubtitleCue? in
                guard let cleaned = SubtitleTextCleaner.cleanSDH(cue.text), !cleaned.isEmpty else { return nil }
                return SubtitleCue(start: cue.start, end: cue.end, text: cleaned.speechText, displayText: cleaned.displayText, speakable: !cleaned.isTagOnly)
            }
            if !subCues.isEmpty {
                let sample = subCues.first(where: { $0.speakable })?.text
                let src = cachedOCR.detectedLanguage ?? sample.map { LangUtil.infer(fromText: $0) } ?? "en"
                sourceLanguage = src
                let needTr = LangUtil.same(src, target.rawValue)
                    ? false
                    : await translator.prepare(source: LangUtil.appleLanguage(fromWhisper: src, sampleText: sample), target: target.localeLanguage)
                let srcIsEn = LangUtil.same(src, "en")
                var allLines: [DubLine] = []
                var idx = 0
                status = "स्क्रीन सबटाइटल से डब तैयार हो रहा है…"
                while idx < subCues.count {
                    if Task.isCancelled || gen != pipelineGen { return }
                    let upper = min(subCues.count, idx + (idx == 0 ? 12 : 40))
                    let slice = Array(subCues[idx..<upper])
                    let built = await buildLinesFromCues(slice, baseID: idx, needTranslate: needTr, srcIsEnglish: srcIsEn, hinglish: hinglish)
                    guard gen == pipelineGen, !Task.isCancelled else { return }
                    engine.append(built)
                    allLines.append(contentsOf: built)
                    processedUntil = max(processedUntil, slice.last?.end ?? 0)
                    idx = upper
                    if !waiting { status = "" }
                }
                processedUntil = max(duration, processedUntil) + 1
                finished = true
                status = ""
                DubCache.save(video: url, target: target, sourceKey: cacheKey, language: src, lines: allLines)
                return
            }
        }

        // 3. If AVFoundation can decode the file (e.g. MP4 opened in VLC mode), use fast AVAssetImageGenerator pre-scan
        if MediaFormat.usesNativeAVPlayer(url) {
            ocrTranslationReady = false
            ocrNeedTranslate = false
            ocrDetectedSrcLang = (ocrLang == .auto) ? nil : ocrLang.rawValue
            ocrNextLineID = 0
            ocrAllBuiltLines = []
            ocrHinglish = hinglish
            let initialLang = ocrDetectedSrcLang
            let result = await LocalAssetOCRScanner.scan(
                url: url,
                duration: duration,
                startTime: initialStartOffset > 12 ? max(0, initialStartOffset - 1.0) : 0,
                ocrLanguage: ocrLang,
                detectedLanguage: initialLang,
                anchor: ocrAnchor
            ) { [weak self] newCues, safeUntil, inferredLang in
                await self?.handleOCRProgress(gen: gen, newCues: newCues, safeUntil: safeUntil, inferredLang: inferredLang)
            }
            guard gen == pipelineGen, !Task.isCancelled else { return }
            finished = true
            processedUntil = max(duration, processedUntil) + 1
            status = ""
            if !ocrAllBuiltLines.isEmpty && result.completedFull {
                DubCache.save(video: url, target: target, sourceKey: cacheKey, language: ocrDetectedSrcLang ?? "en", lines: ocrAllBuiltLines)
            }
            return
        }

        // 4. MKV / AVI / WebM (PGS/VobSub or hardsubs):
        //    Extract PGS/VobSub packet timestamps if present, then try seekable ~3 fps ahead-of-time
        //    pre-scan via background VLCMediaPlayer + saveVideoSnapshot; fall back smoothly to live 3 fps OCR.
        ocrTranslationReady = false
        ocrNeedTranslate = false
        ocrDetectedSrcLang = (ocrLang == .auto) ? nil : ocrLang.rawValue
        ocrNextLineID = 0
        ocrAllBuiltLines = []
        ocrHinglish = hinglish

        let pgsInfo = hasImageTracks
            ? await SubtitleExtractor.extractMKVImageSubtitlePackets(url: url, preferredLang: target.rawValue)
            : nil
        guard gen == pipelineGen, !Task.isCancelled else { return }
        if let pgsLang = pgsInfo?.language, ocrDetectedSrcLang == nil {
            ocrDetectedSrcLang = pgsLang
            sourceLanguage = pgsLang
        }

        let packets = pgsInfo?.packets ?? []
        if duration > 0.5, let probeView = activeProbeView {
            status = "स्क्रीन सबटाइटल पहले से पढ़ रहा हूँ…"
            let preScanWorked = await runSeekableVLCOcrPreScan(
                gen: gen,
                probeView: probeView,
                ocrLang: ocrLang,
                packets: packets,
                hasImageTracks: hasImageTracks,
                cacheKey: cacheKey
            )
            if preScanWorked || gen != pipelineGen || Task.isCancelled {
                return
            }
        }

        // Fallback: live ~3 fps OCR directly from the playing VLC player (saveVideoSnapshot + drawable capture)
        startLiveVLCOcrLoop(gen: gen, ocrLang: ocrLang, hasImageTracks: hasImageTracks)
    }

    /// Ahead-of-playback ~3 fps (or PGS packet-guided) pre-scan using an offscreen muted `VLCMediaPlayer`
    /// and `saveVideoSnapshot(at:withWidth:andHeight:)`. Returns `false` quickly if offscreen snapshots fail
    /// so caller immediately switches to live OCR without stalling playback.
    private func runSeekableVLCOcrPreScan(
        gen: Int,
        probeView: UIView,
        ocrLang: OCRLanguageOption,
        packets: [SubtitlePacketTime],
        hasImageTracks: Bool,
        cacheKey: String
    ) async -> Bool {
        let media = VLCMedia(url: url)
        media.addOption(":no-audio")
        if !hasImageTracks {
            media.addOption(":no-spu")
        }

        let sp = VLCMediaPlayer()
        sp.media = media
        sp.drawable = probeView
        self.scannerPlayer = sp

        defer {
            sp.stop()
            sp.drawable = nil
            if self.scannerPlayer === sp { self.scannerPlayer = nil }
        }

        _ = sp.play()
        // Give VLC up to 1.2 s to open video decoder & report seekable
        var opened = false
        for _ in 0..<12 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard gen == pipelineGen, !Task.isCancelled else { return true }
            if sp.isPlaying || sp.state == .playing || sp.state == .paused {
                opened = true
                break
            }
        }
        guard opened, sp.isSeekable else { return false }

        if hasImageTracks {
            let rawIdxs: [Any]? = sp.videoSubTitlesIndexes
            if let idxs = rawIdxs,
               let firstValid = idxs.compactMap({ ($0 as? NSNumber)?.intValue }).first(where: { $0 >= 0 }) {
                sp.currentVideoSubTitleIndex = numericCast(firstValid)
            }
        }
        sp.pause()

        let tmpDir = FileManager.default.temporaryDirectory
        let snapFile = tmpDir.appendingPathComponent("vd_vlc_scan_\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: snapFile) }

        let totalDur = duration
        let startScan = initialStartOffset > 12.0 && initialStartOffset < max(0, totalDur - 5.0)
            ? max(0, initialStartOffset - 1.0)
            : 0.0
        let scannedFromZero = startScan <= 1.0
        let step: Double = 0.34 // ~3 fps

        // Build sample times: if PGS packets exist, sample around packet starts + clears; else uniform ~3 fps
        var sampleTimes: [Double] = []
        if !packets.isEmpty {
            for pk in packets {
                if pk.t < startScan { continue }
                if pk.size >= 40 {
                    sampleTimes.append(min(totalDur - 0.05, pk.t + 0.12))
                    let mid = pk.t + max(0.35, min(1.2, pk.dur * 0.5))
                    if mid < totalDur - 0.05 { sampleTimes.append(mid) }
                } else {
                    // Clear packet -> sample right after clear so CueTracker closes the cue cleanly
                    sampleTimes.append(min(totalDur - 0.05, pk.t + 0.08))
                }
            }
            sampleTimes = Array(Set(sampleTimes.map { ($0 * 100).rounded() / 100 })).sorted()
        }
        if sampleTimes.isEmpty {
            var t = startScan
            while t <= totalDur {
                sampleTimes.append(t)
                t += step
            }
        }

        let trackerBox = VLCOcrTrackerBox()
        var consecutiveSnapFails = 0
        var producedAnySnap = false
        var lastReportT = startScan

        var idx = 0
        while idx < sampleTimes.count {
            guard gen == pipelineGen, !Task.isCancelled else { return true }

            if let seekT = await ocrAnchor.consumeSeekRequest() {
                if let jumpIdx = sampleTimes.firstIndex(where: { $0 >= max(0, seekT - 0.8) }) {
                    idx = jumpIdx
                    await trackerBox.reset()
                }
            }

            let t = sampleTimes[idx]
            sp.time = VLCTime(int: Int32(clamping: Int(t * 1000)))
            // Brief settle for VLC decoder frame after seek
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard gen == pipelineGen, !Task.isCancelled else { return true }

            if let cg = await takeVLCSnapshot(player: sp, fileURL: snapFile, timeoutMs: 260) {
                producedAnySnap = true
                consecutiveSnapFails = 0
                let curDetected = ocrDetectedSrcLang
                let stepRes = await trackerBox.processFrame(
                    cg,
                    at: t,
                    checkTop: idx % 2 == 0,
                    ocrLang: ocrLang,
                    detectedLanguage: curDetected
                )

                guard gen == pipelineGen, !Task.isCancelled else { return true }
                let snappedNew = packets.isEmpty ? stepRes.newCues : OCRCore.snapCuesToPackets(stepRes.newCues, packets: packets)
                if !snappedNew.isEmpty || t - lastReportT >= 1.5 {
                    lastReportT = t
                    await handleOCRProgress(gen: gen, newCues: snappedNew, safeUntil: stepRes.safeUntil, inferredLang: stepRes.detectedLang)
                }
            } else {
                consecutiveSnapFails += 1
                if !producedAnySnap && consecutiveSnapFails >= 3 {
                    return false // Offscreen vout snapshot unavailable -> switch to live OCR immediately
                }
            }

            let playhead = await ocrAnchor.currentPlayhead()
            if t > playhead + 60.0 {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            idx += 1
        }

        let flushed = await trackerBox.flushAndMerge(tEnd: totalDur)
        let merged = packets.isEmpty ? flushed.allMerged : OCRCore.snapCuesToPackets(flushed.allMerged, packets: packets)
        if !flushed.tailNew.isEmpty {
            let snappedTail = packets.isEmpty ? flushed.tailNew : OCRCore.snapCuesToPackets(flushed.tailNew, packets: packets)
            await handleOCRProgress(gen: gen, newCues: snappedTail, safeUntil: totalDur + 1.0, inferredLang: nil)
        }

        finished = true
        processedUntil = max(totalDur, processedUntil) + 1
        status = ""
        if ocrAllBuiltLines.isEmpty {
            warning = "स्क्रीन पर सबटाइटल नहीं मिले — स्रोत बदलकर 'आवाज़ से (Whisper)' चुनें।"
        } else if scannedFromZero && !merged.isEmpty {
            OCRCache.save(url: url, ocrLanguage: ocrLang, detectedLanguage: ocrDetectedSrcLang, duration: totalDur, complete: true, cues: merged)
            DubCache.save(video: url, target: target, sourceKey: cacheKey, language: ocrDetectedSrcLang ?? "en", lines: ocrAllBuiltLines)
        }
        return true
    }

    /// Live ~3 fps OCR loop directly on the active VLC player (when seekable offscreen scan isn't available).
    private func startLiveVLCOcrLoop(gen: Int, ocrLang: OCRLanguageOption, hasImageTracks: Bool) {
        usingLiveOCR = true
        waiting = false
        gatedPauseApplied = false
        finished = true
        processedUntil = max(duration, 3600) + 1
        status = "स्क्रीन सबटाइटल लाइव पढ़ रहा हूँ…"
        if !userPaused && !player.isPlaying {
            _ = player.play()
            applyEffectiveRate()
        }
        if hasImageTracks {
            enableFirstNonDisabledSubtitleTrack()
        }

        liveOCRTask?.cancel()
        liveOCRTask = Task { [weak self] in
            guard let self else { return }
            await self.liveOCREmitter.reset()
            while !Task.isCancelled && gen == self.pipelineGen {
                if self.dubEnabled && self.player.isPlaying && !self.isScrubbing {
                    let tNow = self.currentTime
                    if let cg = await self.captureFrameFromMainPlayer() {
                        let detected = self.ocrDetectedSrcLang
                        let res = await self.liveOCREmitter.processFullFrame(
                            cg,
                            at: tNow,
                            ocrLanguage: ocrLang,
                            detectedLanguage: detected,
                            quality: .fast
                        )
                        guard !Task.isCancelled, gen == self.pipelineGen else { break }
                        if let cue = res.cue {
                            await self.handleOCRProgress(gen: gen, newCues: [cue], safeUntil: tNow + 3.0, inferredLang: res.detectedLanguage)
                            self.status = ""
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: 330_000_000) // ~3 fps
            }
        }
    }

    private func captureFrameFromMainPlayer() async -> CGImage? {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vd_vlc_live_\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmp) }
        if let cg = await takeVLCSnapshot(player: player, fileURL: tmp, timeoutMs: 180) {
            return cg
        }
        // Fallback: capture visible VLC drawable view hierarchy
        guard let view = activeDrawableView, view.bounds.width > 40, view.bounds.height > 40 else { return nil }
        let renderer = UIGraphicsImageRenderer(bounds: view.bounds)
        let img = renderer.image { _ in
            _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
        }
        return img.cgImage
    }

    private func takeVLCSnapshot(player vlcPlayer: VLCMediaPlayer, fileURL: URL, timeoutMs: Int) async -> CGImage? {
        let fm = FileManager.default
        try? fm.removeItem(at: fileURL)
        let snapW = 960
        let snapH = 0
        vlcPlayer.saveVideoSnapshot(at: fileURL.path, withWidth: numericCast(snapW), andHeight: numericCast(snapH))
        let attempts = max(1, timeoutMs / 25)
        for _ in 0..<attempts {
            try? await Task.sleep(nanoseconds: 25_000_000)
            if fm.fileExists(atPath: fileURL.path),
               let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
               let sz = attrs[.size] as? Int, sz > 256,
               let data = try? Data(contentsOf: fileURL),
               let ui = UIImage(data: data),
               let cg = ui.cgImage {
                return cg
            }
        }
        return nil
    }

    private func handleOCRProgress(gen: Int, newCues: [OCRCue], safeUntil: Double, inferredLang: String?) async {
        guard gen == pipelineGen, !Task.isCancelled else { return }
        if waiting && !usingLiveOCR {
            let clockNow = LocalDubSession.clock(max(0, safeUntil))
            let clockDur = duration > 0 ? " / \(LocalDubSession.clock(duration))" : ""
            status = "स्क्रीन सबटाइटल पढ़ रहा हूँ… \(clockNow)\(clockDur)"
        } else if !usingLiveOCR {
            status = ""
        }

        if !newCues.isEmpty {
            let cleanedCues = newCues.compactMap { cue -> SubtitleCue? in
                guard let cleaned = SubtitleTextCleaner.cleanSDH(cue.text), !cleaned.isEmpty else { return nil }
                return SubtitleCue(
                    start: cue.start,
                    end: cue.end,
                    text: cleaned.speechText,
                    displayText: cleaned.displayText,
                    speakable: !cleaned.isTagOnly
                )
            }
            if !cleanedCues.isEmpty {
                if ocrDetectedSrcLang == nil {
                    let sample = cleanedCues.first(where: { $0.speakable })?.text
                    ocrDetectedSrcLang = inferredLang ?? sample.map { LangUtil.infer(fromText: $0) } ?? "en"
                    sourceLanguage = ocrDetectedSrcLang
                }
                let srcLang = ocrDetectedSrcLang ?? "en"
                if !ocrTranslationReady {
                    let sample = cleanedCues.first(where: { $0.speakable })?.text
                    if LangUtil.same(srcLang, target.rawValue) {
                        ocrNeedTranslate = false
                    } else {
                        let canTr = await translator.prepare(
                            source: LangUtil.appleLanguage(fromWhisper: srcLang, sampleText: sample),
                            target: target.localeLanguage
                        )
                        ocrNeedTranslate = canTr
                        if !canTr {
                            warning = "इस भाषा का अनुवाद उपलब्ध नहीं है — मूल सबटाइटल बोल रहा हूँ।"
                        }
                    }
                    ocrTranslationReady = true
                }

                guard gen == pipelineGen, !Task.isCancelled else { return }
                let baseID = ocrNextLineID
                ocrNextLineID += cleanedCues.count
                let built = await buildLinesFromCues(
                    cleanedCues,
                    baseID: baseID,
                    needTranslate: ocrNeedTranslate,
                    srcIsEnglish: LangUtil.same(srcLang, "en"),
                    hinglish: ocrHinglish
                )
                guard gen == pipelineGen, !Task.isCancelled else { return }
                if !built.isEmpty {
                    engine.append(built)
                    ocrAllBuiltLines.append(contentsOf: built)
                }
            }
        }

        if safeUntil > processedUntil {
            processedUntil = safeUntil
        }
    }

    // MARK: - Source 3: Whisper Speech Recognition (Headless VLC Audio Extract -> WhisperKit)

    private func runWhisperDub(gen: Int, model: String, hinglish: Bool, perChar: Bool) async throws {
        activeSource = .whisper
        let cacheKey = "whisper-\(model)"

        if let cached = DubCache.load(video: url, target: target, sourceKey: cacheKey) {
            sourceLanguage = cached.language
            engine.setLines(cached.lines)
            processedUntil = max(duration, cached.lines.last?.end ?? 0) + 1
            finished = true
            status = ""
            return
        }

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
        guard gen == pipelineGen, !Task.isCancelled else { loader.cancel(); return }

        let sr = Double(AudioExtractor.sampleRate)
        let sampleDuration = Double(samples.count) / sr
        if duration <= 0 && sampleDuration > 0 { duration = sampleDuration }

        let readyNow = await Transcriber.shared.isLoaded(model)
        if !modelReady && !readyNow {
            status = "आवाज़ पहचानने वाला मॉडल तैयार हो रहा है… (पहली बार 1–2 मिनट)"
        }
        try await loader.value
        guard gen == pipelineGen, !Task.isCancelled else { return }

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
            if Task.isCancelled || gen != pipelineGen { return }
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
            guard gen == pipelineGen, !Task.isCancelled else { return }
            if language == nil && !result.segments.isEmpty {
                language = result.language
                sourceLanguage = result.language
                (translate, englishPivot) = await setUpTranslation(from: result.language)
                if englishPivot {
                    let again = try await Transcriber.shared.transcribe(Array(samples[pos..<end]), language: language, toEnglish: true)
                    guard gen == pipelineGen, !Task.isCancelled else { return }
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
            DubCache.save(video: url, target: target, sourceKey: cacheKey, language: language ?? "", lines: all)
        }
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
            let batch = zip(texts, merged).map { ($0.0, sourceIsEnglish ? $0.1.text : nil) }
            texts = await Hinglish.shared.convertBatch(batch)
        }
        let sr = Double(AudioExtractor.sampleRate)
        let lines = merged.enumerated().map { i, s in
            DubLine(id: startID + i, start: s.start, end: s.end, source: s.text, text: texts[i],
                    pitch: perChar ? AudioExtractor.medianPitch(samples, from: Int(s.start * sr), to: Int(s.end * sr)) : nil,
                    speakable: true)
        }.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        engine.append(lines)
        return lines
    }
}

// MARK: - Actor-Isolated Tracker Box for Seekable VLC Pre-Scan

private actor VLCOcrTrackerBox {
    private let bottom = OCRCueTracker(minDur: 0.25, maxDur: 10.0, mergeSim: 0.72, sigThreshold: 0.16, isTopBand: false)
    private let top = OCRCueTracker(minDur: 0.25, maxDur: 10.0, mergeSim: 0.72, sigThreshold: 0.16, isTopBand: true)
    private var emittedBottomCount = 0
    private var emittedTopCount = 0

    func reset() {
        bottom.reset()
        top.reset()
        emittedBottomCount = 0
        emittedTopCount = 0
    }

    func processFrame(
        _ cg: CGImage,
        at t: Double,
        checkTop: Bool,
        ocrLang: OCRLanguageOption,
        detectedLanguage: String?
    ) -> (newCues: [OCRCue], safeUntil: Double, detectedLang: String?) {
        var langHit: String?
        if let bottomBand = VisionOCR.cropBand(from: cg, topFraction: 0.70, heightFraction: 0.30),
           let (rgba, bw, bh) = VisionOCR.extractRGBA(from: bottomBand) {
            langHit = LocalAssetOCRScanner.processBand(
                rgba: rgba, width: bw, height: bh, fullFrameHeight: cg.height,
                timestamp: t, tracker: bottom, ocrLanguage: ocrLang,
                detectedLanguage: detectedLanguage, quality: .accurate
            )
        }
        if checkTop,
           let topBand = VisionOCR.cropBand(from: cg, topFraction: 0.0, heightFraction: 0.20),
           let (rgbaTop, tw, th) = VisionOCR.extractRGBA(from: topBand) {
            let tl = LocalAssetOCRScanner.processBand(
                rgba: rgbaTop, width: tw, height: th, fullFrameHeight: cg.height,
                timestamp: t, tracker: top, ocrLanguage: ocrLang,
                detectedLanguage: detectedLanguage ?? langHit, quality: .accurate
            )
            if langHit == nil { langHit = tl }
        }

        var newlyFinalized: [OCRCue] = []
        if bottom.cues.count > emittedBottomCount {
            newlyFinalized.append(contentsOf: bottom.cues[emittedBottomCount..<bottom.cues.count])
            emittedBottomCount = bottom.cues.count
        }
        if top.cues.count > emittedTopCount {
            let newTops = Array(top.cues[emittedTopCount..<top.cues.count])
            emittedTopCount = top.cues.count
            for tc in newTops {
                let overlaps = bottom.cues.contains { b in b.start < tc.end - 0.1 && tc.start < b.end - 0.1 }
                if !overlaps && !bottom.hasActiveCue {
                    newlyFinalized.append(tc)
                }
            }
        }
        newlyFinalized.sort { $0.start < $1.start }
        return (newlyFinalized, bottom.safeUntil(scannedT: t), langHit)
    }

    func flushAndMerge(tEnd: Double) -> (tailNew: [OCRCue], allMerged: [OCRCue]) {
        bottom.flush(tEnd: tEnd)
        top.flush(tEnd: tEnd)
        var tail: [OCRCue] = []
        if bottom.cues.count > emittedBottomCount {
            tail.append(contentsOf: bottom.cues[emittedBottomCount..<bottom.cues.count])
            emittedBottomCount = bottom.cues.count
        }
        if top.cues.count > emittedTopCount {
            let newTops = Array(top.cues[emittedTopCount..<top.cues.count])
            emittedTopCount = top.cues.count
            for tc in newTops {
                let overlaps = bottom.cues.contains { b in b.start < tc.end - 0.1 && tc.start < b.end - 0.1 }
                if !overlaps { tail.append(tc) }
            }
        }
        tail.sort { $0.start < $1.start }
        let allMerged = OCRCore.mergeBandCues(bottom: bottom.cues, top: top.cues)
        return (tail, allMerged)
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
        if let native = try? await AudioExtractor.extract16kMono(url: url), !native.isEmpty {
            return native
        }
        if cancelled || Task.isCancelled { throw CancellationError() }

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
        try await Task.detached(priority: .userInitiated) { () throws -> [Float] in
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count > 44 else { return [Float]() }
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
            guard pcmOffset < data.count else { return [Float]() }
            let sampleCount = (data.count - pcmOffset) / 2
            guard sampleCount > 0 else { return [Float]() }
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
