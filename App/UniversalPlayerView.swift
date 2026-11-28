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

// MARK: - VLC Player Screen + Controls + Dub Options

struct VLCPlayerScreen: View {
    @EnvironmentObject var state: AppState
    @StateObject private var session: VLCDubSession
    @State private var showSource = false
    @State private var showControls = true
    @State private var isFullScreen = false
    @State private var orbPanelOpen = false
    @State private var hideTask: Task<Void, Never>?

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
                    .padding(.horizontal, 14).padding(.top, 8)
            }

            DubStrip(
                engine: session.engine,
                status: session.dubEnabled ? session.status : "डब बंद है — मूल आवाज़ चल रही है",
                warning: session.error ?? session.warning,
                showSource: showSource
            )

            List {
                if let lang = session.sourceLanguage {
                    LabeledContent("वीडियो की भाषा", value: LangUtil.displayName(lang))
                }
                if session.usingCaptions {
                    LabeledContent("तरीका", value: "वीडियो की सबटाइटल से (तेज़)")
                }

                Toggle("डब आवाज़ चालू", isOn: Binding(
                    get: { session.dubEnabled },
                    set: { session.setDubEnabled($0, state: state) }
                ))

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

                Picker("स्पीड (Speed)", selection: Binding(
                    get: { session.userSpeed },
                    set: { session.setUserSpeed($0) }
                )) {
                    Text("0.75×").tag(Float(0.75))
                    Text("1×").tag(Float(1.0))
                    Text("1.25×").tag(Float(1.25))
                    Text("1.5×").tag(Float(1.5))
                    Text("2×").tag(Float(2.0))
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
                }

                Toggle("मूल लाइन भी दिखाएँ", isOn: $showSource)

                Section("लाइनें") {
                    LinesList(engine: session.engine)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
        .background(Theme.deep.ignoresSafeArea())
        .translationHost(session.translator)
        .navigationTitle(session.url.deletingPathExtension().lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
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
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 10))
                            .padding(.bottom, showControls ? 76 : 24)
                    }
                    .allowsHitTesting(false)
                }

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
                    statusText: !session.status.isEmpty ? session.status : (session.dubEnabled ? "डब चालू · \(state.target.hindiName)" : "डब बंद"),
                    onInteract: { scheduleHideControls() }
                )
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
            VLCVideoSurface(session: session, isFullScreenSurface: fullScreen)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showControls.toggle()
                    }
                    if showControls { scheduleHideControls() }
                }

            if session.buffering {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                    .allowsHitTesting(false)
            }

            if showControls {
                controlsOverlay(fullScreen: fullScreen)
            }
        }
    }

    private func controlsOverlay(fullScreen: Bool) -> some View {
        ZStack {
            Color.black.opacity(0.38)
                .contentShape(Rectangle())
                .onTapGesture {
                    if orbPanelOpen {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) { orbPanelOpen = false }
                    } else {
                        withAnimation(.easeInOut(duration: 0.18)) { showControls = false }
                    }
                }

            HStack(spacing: 38) {
                Button {
                    session.skip(by: -10)
                    scheduleHideControls()
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.white)
                }

                Button {
                    session.togglePlay()
                    scheduleHideControls()
                } label: {
                    Image(systemName: session.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(.white)
                }

                Button {
                    session.skip(by: 10)
                    scheduleHideControls()
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }

            VStack {
                if fullScreen {
                    HStack {
                        Button {
                            orbPanelOpen = false
                            isFullScreen = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(16)
                        }
                        Text(session.url.deletingPathExtension().lastPathComponent)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer()
                    }
                }
                Spacer()
                HStack(spacing: 10) {
                    Text(LocalDubSession.clock(session.currentTime))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white)

                    Slider(
                        value: Binding(
                            get: { Double(session.position) },
                            set: { session.scrub(to: Float($0)) }
                        ),
                        in: 0...1,
                        onEditingChanged: { editing in
                            session.finishScrub(editing: editing)
                            scheduleHideControls()
                        }
                    )
                    .tint(Theme.accent)

                    Text(LocalDubSession.clock(session.duration))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white)

                    Button {
                        orbPanelOpen = false
                        isFullScreen.toggle()
                        scheduleHideControls()
                    } label: {
                        Image(systemName: fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(4)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, fullScreen ? 22 : 10)
            }
        }
    }

    private func scheduleHideControls() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, session.isPlaying, !session.isScrubbing, !orbPanelOpen else { return }
            withAnimation(.easeInOut(duration: 0.2)) { showControls = false }
        }
    }
}

// MARK: - UIKit Video Drawable Surface

struct VLCVideoSurface: UIViewRepresentable {
    @ObservedObject var session: VLCDubSession
    let isFullScreenSurface: Bool

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .black
        v.clipsToBounds = true
        v.isUserInteractionEnabled = false
        if isFullScreenSurface {
            session.attachFullScreenView(v)
        } else {
            session.attachInlineView(v)
        }
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    static func dismantleUIView(_ uiView: UIView, coordinator: ()) {
        // Re-attachment to inline view is handled on @MainActor in VLCDubSession
        Task { @MainActor in
            NotificationCenter.default.post(name: .vlcSurfaceDismantled, object: uiView)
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
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var position: Float = 0
    @Published var isScrubbing = false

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

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)

        // Top priority: play the video immediately without waiting for background dub processing.
        _ = player.play()
        applyVolumeImmediate(1.0)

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
    }

    private func launchDubPipeline(state: AppState) {
        work?.cancel()
        audioExtractor?.cancel()
        audioExtractor = nil
        guard dubEnabled else {
            status = ""
            finished = true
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
        work?.cancel(); work = nil
        audioExtractor?.cancel(); audioExtractor = nil
        engine.stop()
        engine.setLines([])
        usingCaptions = false
        finished = false
        processedUntil = 0
        status = ""
        error = nil
        warning = nil
        sourceLanguage = nil
        configureEngine(state: state)
        launchDubPipeline(state: state)
    }

    func setDubEnabled(_ enabled: Bool, state: AppState) {
        dubEnabled = enabled
        if !enabled {
            work?.cancel(); work = nil
            audioExtractor?.cancel(); audioExtractor = nil
            engine.stop()
            applyVolumeImmediate(1.0)
            currentRate = 1.0
            applyEffectiveRate()
        } else if engine.lines.isEmpty {
            restart(state: state)
        }
    }

    func setUserSpeed(_ speed: Float) {
        userSpeed = speed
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
        work?.cancel(); work = nil
        audioExtractor?.cancel(); audioExtractor = nil
        tickTimer?.invalidate(); tickTimer = nil
        fadeTimer?.invalidate(); fadeTimer = nil
        if let dismantleObserver { NotificationCenter.default.removeObserver(dismantleObserver) }
        dismantleObserver = nil
        engine.stop()
        translator.stop()
        player.stop()
        player.drawable = nil
        player.delegate = nil
    }

    // MARK: - Transport Controls

    func togglePlay() {
        if player.isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if player.state == .ended {
                player.position = 0
                engine.stop()
            }
            _ = player.play()
            applyEffectiveRate()
            isPlaying = true
        }
    }

    func skip(by seconds: Double) {
        if duration > 0 {
            let targetSec = max(0, min(duration, currentTime + seconds))
            player.time = VLCTime(int: Int32(clamping: Int(targetSec * 1000)))
            currentTime = targetSec
            position = Float(targetSec / duration)
        } else if seconds > 0 {
            player.jumpForward(Int32(seconds))
        } else {
            player.jumpBackward(Int32(-seconds))
        }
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
        } else {
            isScrubbing = true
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

    // MARK: - Periodic Sync & VLCMediaPlayerDelegate

    private func startTickTimer() {
        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncFromPlayer() }
        }
    }

    private func syncFromPlayer() {
        let playingNow = player.isPlaying
        if isPlaying != playingNow { isPlaying = playingNow }

        let st = player.state
        let isBuf = (st == .opening || st == .buffering) && !playingNow
        if buffering != isBuf { buffering = isBuf }
        if st == .error && error == nil {
            error = "यह वीडियो चलाने में दिक्कत आई।"
        }

        let tObj: VLCTime? = player.time
        let ms = Int(tObj?.intValue ?? 0)
        if !isScrubbing && ms >= 0 {
            currentTime = Double(ms) / 1000.0
            let pos = player.position
            if pos.isFinite && pos >= 0 && pos <= 1 { position = pos }
        }

        let mediaObj: VLCMedia? = player.media
        let lenObj: VLCTime? = mediaObj?.length
        let lenMs = Int(lenObj?.intValue ?? 0)
        if lenMs > 0 {
            let d = Double(lenMs) / 1000.0
            if abs(d - duration) > 0.5 { duration = d }
        }

        refreshTracksIfNeeded()

        if dubEnabled {
            engine.tick(time: currentTime, playing: playingNow)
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

    // MARK: - Dub Pipeline (Cache -> Subtitles -> Whisper Fallback)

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
            status = "सबटाइटल देख रहा हूँ…"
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
            var pos = 0
            let chunk = Int(28 * sr)

            while pos < samples.count {
                if Task.isCancelled { return }
                var end = min(samples.count, pos + chunk)
                if end < samples.count {
                    let cut = AudioExtractor.quietCut(samples, near: end)
                    if cut > pos + Int(5 * sr) { end = cut }
                }
                status = "सुन रहा हूँ और अनुवाद कर रहा हूँ… \(LocalDubSession.clock(Double(pos) / sr)) / \(LocalDubSession.clock(max(duration, sampleDuration)))"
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
                        processedUntil = Double(end) / sr
                        continue
                    }
                }
                let srcIsEnglish = englishPivot || LangUtil.same(language, "en")
                all += try await makeLines(result.segments, offset: Double(pos) / sr, chunkEnd: Double(end) / sr,
                                           samples: samples, startID: all.count, translate: translate,
                                           sourceIsEnglish: srcIsEnglish, hinglish: hinglish, perChar: perChar)
                pos = end
                processedUntil = Double(end) / sr
            }

            finished = true
            status = ""
            if all.isEmpty { warning = "इस वीडियो में बोली नहीं मिली।" }
            DubCache.save(video: url, target: target, model: model, language: language ?? "", lines: all)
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

        status = "सबटाइटल से \(target.hindiName) डब तैयार हो रहा है…"
        let cues = extracted.cues
        let srcIsEn = LangUtil.same(src, "en")
        var allLines: [DubLine] = []
        var idx = 0

        // Translate a small initial batch first so dubbing begins almost immediately, then larger batches.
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
            let built = slice.enumerated().map { offset, cue in
                DubLine(id: idx + offset, start: cue.start, end: cue.end, source: cue.text, text: texts[offset], pitch: nil)
            }.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }

            engine.append(built)
            allLines.append(contentsOf: built)
            processedUntil = slice.last?.end ?? processedUntil
            idx = upper
            status = idx < cues.count
                ? "सबटाइटल अनुवाद हो रहा है… \(idx)/\(cues.count)"
                : ""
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

        // 3. Secondary container fallback: AAC in MPEG-TS (MobileVLCKit's most resilient iOS muxer) -> AVAssetReader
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
            // Fail fast if nothing is written after 6 seconds so we can try the secondary mux
            if ticks >= 24 && sz <= 44 {
                p.stop()
                return false
            }
            // Guard against stuck stream at EOF after data stopped growing for 8 seconds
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
            // Locate the "data" chunk in RIFF WAV header (defaulting to offset 44)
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
