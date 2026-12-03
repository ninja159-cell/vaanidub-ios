import AVFoundation
import Combine
import CommonCrypto
import Foundation
import SwiftUI
import WebKit

/// Any other website: browse it, dub live from page captions, or tap-to-pick & download the video.
@MainActor
final class WebFinder: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate {
    struct FrameState {
        var urls: [URL]
        var blob: Bool
        var hasBlobUrl: Bool
        var count: Int
        var picked: Bool
        var page: URL?
        var isTop: Bool
    }

    @Published var videos: [URL] = []
    @Published var onlyStreams = false
    @Published var hasBlobUrl = false
    @Published var picked = false
    @Published var count = 0
    @Published var title = ""
    @Published var currentPageURL: URL
    @Published var youtubeID: String?
    @Published var pickWarning: String?
    @Published var extractedBlobFile: URL?
    @Published var extractingBlob = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isLoading = false

    /// Live-dub messages (tick / cue / capmode / pcm / panel) are handed to the live session.
    var onLive: (([String: Any]) -> Void)?
    var onPageNavigated: (() -> Void)?
    var onFullscreenRequest: ((Bool?) -> Void)?
    weak var webView: WKWebView?
    let start: URL
    private var frames: [String: FrameState] = [:]
    private var blobTimeoutTask: Task<Void, Never>?

    init(start: URL) {
        self.start = start
        self.currentPageURL = start
    }

    func js(_ code: String) { webView?.evaluateJavaScript(code) }

    func makeWebView() -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.isElementFullscreenEnabled = false
        let ucc = WKUserContentController()
        // Inject fullscreen interceptor + stream/caption hooks at document start across all frames.
        ucc.addUserScript(WKUserScript(source: ScriptLoader.js("fs-hook"), injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(source: ScriptLoader.js("web-find"), injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(source: ScriptLoader.js("web-capture"), injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.add(WeakScriptHandler(self), name: "vdweb")
        cfg.userContentController = ucc
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.load(URLRequest(url: start))
        webView = wv
        return wv
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any],
              let type = m["type"] as? String else { return }

        switch type {
        case "videos":
            let frameKey = (m["frame"] as? String) ?? "top"
            let isTop = (m["isTop"] as? Bool) ?? true
            let urls = (m["urls"] as? [String] ?? []).compactMap(URL.init(string:))
            let blob = (m["blob"] as? Bool) ?? false
            let hasBlob = (m["hasBlobUrl"] as? Bool) ?? false
            let cnt = (m["count"] as? Int) ?? 0
            let isPicked = (m["picked"] as? Bool) ?? false
            let page = (m["page"] as? String).flatMap(URL.init(string:))

            if isTop {
                if let t = m["title"] as? String, !t.isEmpty { title = t }
                if let p = page { currentPageURL = p }
            }
            frames[frameKey] = FrameState(
                urls: urls, blob: blob, hasBlobUrl: hasBlob,
                count: cnt, picked: isPicked, page: page, isTop: isTop
            )
            recomputeMergedState()

        case "picked":
            let ok = (m["ok"] as? Bool) ?? false
            if ok {
                pickWarning = nil
                picked = true
                if let rawUrls = m["urls"] as? [String] {
                    let parsed = rawUrls.compactMap(URL.init(string:))
                    if !parsed.isEmpty { videos = parsed }
                }
            } else {
                pickWarning = "वहाँ कोई वीडियो नहीं मिला — पहले वीडियो चलाएँ और सीधे वीडियो पर टैप करें।"
            }

        case "blobfile":
            extractingBlob = false
            guard let b64 = m["data"] as? String,
                  let data = Data(base64Encoded: b64), !data.isEmpty else {
                pickWarning = "यह वीडियो सीधे सेव नहीं हो पाया — कृपया लाइव डब इस्तेमाल करें।"
                return
            }
            let mime = (m["mime"] as? String)?.lowercased() ?? "video/mp4"
            let ext = Downloader.extensionForMime(mime) ?? "mp4"
            let rawTitle = (m["title"] as? String) ?? "video"
            let safeStem = rawTitle
                .replacingOccurrences(of: "[^\\p{L}\\p{N}._-]+", with: "_", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
            let baseName = safeStem.isEmpty ? "video" : String(safeStem.prefix(50))
            let dest = VideoLibrary.folder(for: .downloads).appendingPathComponent("\(baseName)-\(Int(Date().timeIntervalSince1970)).\(ext)")
            do {
                try data.write(to: dest, options: .atomic)
                extractedBlobFile = dest
            } catch {
                pickWarning = "फाइल सेव नहीं हो पाई: \(error.localizedDescription)"
            }

        case "blobfail":
            extractingBlob = false
            let reason = (m["reason"] as? String) ?? ""
            if reason == "too-large" {
                pickWarning = "यह इन-मेमोरी स्ट्रीम बहुत बड़ी है — कृपया ऊपर 'लाइव डब' इस्तेमाल करें या सीधा लिंक पेस्ट करें।"
            } else {
                pickWarning = "यह स्ट्रीम (MSE/DRM) सीधे फाइल के रूप में डाउनलोड नहीं हो सकती — कृपया 'लाइव डब' इस्तेमाल करें।"
            }

        case "fullscreen":
            if (m["toggle"] as? Bool) == true {
                onFullscreenRequest?(nil)
            } else if let enter = m["enter"] as? Bool {
                onFullscreenRequest?(enter)
            } else {
                onFullscreenRequest?(true)
            }

        default:
            onLive?(m)
        }
    }

    private func recomputeMergedState() {
        let all = Array(frames.values)
        let totalCount = all.reduce(0) { $0 + $1.count }
        count = totalCount

        // Choose best frame: user-picked video frame > frame with downloadable URLs > frame with active video
        let winner = all.first(where: { $0.picked })
            ?? all.first(where: { !$0.urls.isEmpty && $0.count > 0 })
            ?? all.first(where: { !$0.urls.isEmpty })
            ?? all.first(where: { $0.count > 0 })

        if let w = winner {
            videos = w.urls
            picked = w.picked
            hasBlobUrl = w.hasBlobUrl
            onlyStreams = w.urls.isEmpty && w.blob
        } else {
            videos = []
            picked = false
            hasBlobUrl = false
            onlyStreams = false
        }
    }

    /// Let the person tap the exact video they want (instead of the app guessing).
    func pickVideo() {
        pickWarning = nil
        webView?.evaluateJavaScript("window.__vdPick && __vdPick()")
    }

    func clearPick() {
        pickWarning = nil
        for k in frames.keys { frames[k]?.picked = false }
        recomputeMergedState()
        webView?.evaluateJavaScript("window.__vdClearPick && __vdClearPick()")
    }

    func rescan() {
        webView?.evaluateJavaScript("window.__vdRescan && __vdRescan()")
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() { webView?.reload() }

    /// Navigates to a URL or runs a web search when keywords are typed.
    func navigate(to rawInput: String) {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let targetURL: URL?
        if trimmed.contains(" ") || (!trimmed.contains(".") && !trimmed.contains("://")) {
            var comps = URLComponents(string: "https://duckduckgo.com/")
            comps?.queryItems = [URLQueryItem(name: "q", value: trimmed)]
            targetURL = comps?.url
        } else {
            targetURL = LinkRouter.normalize(trimmed)
        }
        guard let u = targetURL else { return }
        if let yt = LinkRouter.youtubeID(u) {
            youtubeID = yt
            return
        }
        currentPageURL = u
        webView?.load(URLRequest(url: u))
    }

    func tryBlobDownload() {
        extractingBlob = true
        pickWarning = nil
        webView?.evaluateJavaScript("window.__vdExtractBlob && __vdExtractBlob()")
        blobTimeoutTask?.cancel()
        blobTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, let self, self.extractingBlob else { return }
            self.extractingBlob = false
            self.pickWarning = "यह वीडियो स्ट्रीम सीधे डाउनलोड नहीं हो सकती — कृपया ऊपर 'लाइव डब' इस्तेमाल करें।"
        }
    }

    func close() {
        blobTimeoutTask?.cancel()
        blobTimeoutTask = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "vdweb")
        webView?.navigationDelegate = nil
        webView?.stopLoading()
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        blobTimeoutTask?.cancel()
        blobTimeoutTask = nil
        isLoading = true
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        if let u = webView.url {
            currentPageURL = u
        }
        frames.removeAll()
        recomputeMergedState()
        onPageNavigated?()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        if let u = webView.url { currentPageURL = u }
        if let t = webView.title, !t.isEmpty { title = t }
        rescan()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if let url = navigationAction.request.url {
            if let id = LinkRouter.youtubeID(url), navigationAction.targetFrame?.isMainFrame ?? true {
                youtubeID = id
                return .cancel
            }
        }
        return .allow
    }
}

/// Live dub for a video on any website: dubs from page subtitles (HTML5 textTracks, intercepted
/// .vtt/.srt files, or DOM caption overlays) OR on-screen Vision OCR (`WKWebView.takeSnapshot(configuration:)` ~3 fps)
/// with source priority (page subs > screen OCR), track picker, ASS/SDH cleanup, and hint pill.
@MainActor
final class WebLiveDubSession: ObservableObject, DubPlayback {
    @Published var active = false
    @Published var status = ""
    @Published var warning: String?
    @Published var captions = false
    @Published var captionsVisible = true
    @Published var userSpeed: Float = 1.0

    // Subtitle source selection, track picker & screen-subtitles hint
    @Published var sourceChoice: SubtitleSourceChoice = .auto
    @Published var activeSource: ActiveSubtitleSource = .none
    @Published var availableTracks: [SubtitleTrackOption] = []
    @Published var selectedTrackID: String? = nil
    @Published var screenSubtitlesAlsoFound = false
    @Published var screenHintDismissed = false

    var showScreenHint: Bool {
        screenSubtitlesAlsoFound && !screenHintDismissed && activeSource == .textSubtitles
    }

    let engine = DubEngine()
    let translator = TranslatorBridge()
    let transport = PlayerTransport()
    private let finder: WebFinder
    private weak var appState: AppState?
    private var target: DubLanguage = .hi
    private var ocrLanguage: OCRLanguageOption = .auto
    private var hinglish = true
    private var muteWhileSpeaking = true
    private var nextID = 0
    private var capLang = ""
    private var prepared = false
    private var canTranslate = false
    private var lastSrc = ""
    private var lastTickTime: Double = 0
    private var isVideoPlaying = false
    private var seenCueKeys: [String: Date] = [:]

    private var videoRect: CGRect = .zero
    private var overlayRects: [CGRect] = []
    private let liveOCR = LiveOCREmitter()
    private var ocrDetectedLang: String? = nil
    private var ocrPrepared = false
    private var ocrCanTranslate = false
    private var sessionGen = 0

    private var pendingCues: [[String: Any]] = []
    private var cueDraining = false
    private var cueDrainTask: Task<Void, Never>?
    private var ocrTask: Task<Void, Never>?
    private var screenProbeTask: Task<Void, Never>?
    private var autoFallbackTask: Task<Void, Never>?
    private var lineSub: AnyCancellable?
    private(set) var isInFullScreen = false

    func setFullScreenState(_ on: Bool) {
        isInFullScreen = on
        if on {
            screenProbeTask?.cancel()
            screenProbeTask = nil
        }
        finder.js("window.__vdSetAppFullscreen && __vdSetAppFullscreen(\(on ? "true" : "false"))")
        try? AVAudioSessionHelper.activate()
        engine.handleAudioSessionOrEngineRecovered()
    }

    init(finder: WebFinder) {
        self.finder = finder
        engine.playback = self
        finder.onLive = { [weak self] m in self?.handle(m) }
        finder.onPageNavigated = { [weak self] in self?.onPageNavigated() }
        lineSub = engine.$current.sink { [weak self] cur in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.active, let cur, cur.speakable {
                    self.status = "डब बोल रहा है · \(self.target.hindiName)"
                } else if self.active, self.activeSource == .screenOCR {
                    self.status = "स्क्रीन सबटाइटल पढ़ रहा हूँ · \(self.target.hindiName)"
                } else if self.active, self.captions {
                    self.status = "सुन रहा हूँ… (\(self.target.hindiName) डब चालू)"
                }
                self.syncPanel(lineText: cur?.text ?? "")
            }
        }
    }

    private func onPageNavigated() {
        cancelAsyncWork()
        engine.stop()
        engine.setLines([])
        captions = false
        availableTracks = []
        selectedTrackID = nil
        screenSubtitlesAlsoFound = false
        screenHintDismissed = false
        activeSource = .none
        prepared = false
        canTranslate = false
        ocrPrepared = false
        ocrCanTranslate = false
        ocrDetectedLang = (ocrLanguage == .auto) ? nil : ocrLanguage.rawValue
        lastSrc = ""
        lastTickTime = 0
        isVideoPlaying = false
        videoRect = .zero
        overlayRects = []
        pendingCues.removeAll()
        seenCueKeys.removeAll()
        let emitter = liveOCR
        Task { await emitter.reset() }
        if active {
            startPipelineForCurrentSource()
        }
    }

    private func cancelAsyncWork() {
        sessionGen += 1
        cueDrainTask?.cancel(); cueDrainTask = nil
        cueDraining = false
        ocrTask?.cancel(); ocrTask = nil
        screenProbeTask?.cancel(); screenProbeTask = nil
        autoFallbackTask?.cancel(); autoFallbackTask = nil
    }

    private func enqueueCue(_ m: [String: Any]) {
        pendingCues.append(m)
        guard !cueDraining else { return }
        cueDraining = true
        let gen = sessionGen
        cueDrainTask = Task { @MainActor [weak self] in
            await self?.drainCueQueue(gen: gen)
        }
    }

    private func drainCueQueue(gen: Int) async {
        defer {
            if gen == sessionGen {
                cueDraining = false
                cueDrainTask = nil
            }
        }
        while active && gen == sessionGen && !pendingCues.isEmpty && !Task.isCancelled {
            let batchLimit = engine.lines.isEmpty ? 1 : 8
            let count = min(batchLimit, pendingCues.count)
            let rawBatch = Array(pendingCues.prefix(count))
            pendingCues.removeFirst(count)
            await processCueBatch(rawBatch, gen: gen)
        }
    }

    func configure(state: AppState) {
        self.appState = state
        target = state.target
        ocrLanguage = state.ocrLanguage
        VoiceLibrary.warmUp(state.voiceIDs[state.target.rawValue], for: state.target)
        hinglish = state.hinglish
        muteWhileSpeaking = state.ytMuteWhileSpeaking
        engine.language = target
        engine.voiceMode = state.voiceMode
        engine.originalLevel = Float(state.origVolume)
        engine.autoSlow = state.autoSlow
        engine.preferredVoiceID = state.voiceIDs[target.rawValue].flatMap { $0.isEmpty ? nil : $0 }
        engine.userSpeed = userSpeed
        engine.timingOffset = state.dubOffset
        captionsVisible = (state.captionMode != .off)
        try? AVAudioSessionHelper.activate()
        syncPanel()
    }

    func start() {
        guard !active else { return }
        try? AVAudioSessionHelper.activate()
        VoiceLibrary.warmUp(appState?.voiceIDs[target.rawValue], for: target)
        active = true
        warning = nil
        seenCueKeys.removeAll()
        startPipelineForCurrentSource()
        syncPanel()
    }

    private func startPipelineForCurrentSource() {
        cancelAsyncWork()
        let gen = sessionGen
        ocrPrepared = false
        ocrCanTranslate = false
        ocrDetectedLang = (ocrLanguage == .auto) ? nil : ocrLanguage.rawValue

        switch sourceChoice {
        case .screenOCR:
            activeSource = .screenOCR
            status = "स्क्रीन पर लिखे सबटाइटल पढ़ रहा हूँ…"
            finder.js("window.__vdCap && __vdCap.start()")
            startWebOCRLoop(gen: gen)

        case .whisper:
            activeSource = .none
            status = ""
            warning = "वेब वीडियो में 'आवाज़ से (Whisper)' के लिए पहले वीडियो डाउनलोड करें — लाइव डब के लिए सबटाइटल या स्क्रीन OCR चुनें।"

        case .textSubtitles:
            activeSource = captions ? .textSubtitles : .none
            status = captions
                ? "सुन रहा हूँ… (\(target.hindiName) डब चालू)"
                : "वीडियो चलाइए और सबटाइटल (CC) चालू रखें — सुन रहा हूँ…"
            finder.js("window.__vdCap && __vdCap.start()")
            startBackgroundWebScreenProbe(gen: gen)

        case .auto:
            finder.js("window.__vdCap && __vdCap.start()")
            if captions {
                activeSource = .textSubtitles
                status = "सुन रहा हूँ… (\(target.hindiName) डब चालू)"
                startBackgroundWebScreenProbe(gen: gen)
            } else {
                activeSource = .none
                status = "सबटाइटल या स्क्रीन टेक्स्ट खोज रहा हूँ…"
                // If page provides no text captions within 2.5 s, automatically activate on-screen Vision OCR!
                autoFallbackTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    guard !Task.isCancelled, let self, self.active, gen == self.sessionGen, self.sourceChoice == .auto else { return }
                    if !self.captions {
                        self.activeSource = .screenOCR
                        self.status = "स्क्रीन पर लिखे सबटाइटल पढ़ रहा हूँ…"
                        self.startWebOCRLoop(gen: gen)
                    }
                }
            }
        }
    }

    func stop() {
        active = false
        cancelAsyncWork()
        prepared = false
        ocrPrepared = false
        pendingCues.removeAll()
        seenCueKeys.removeAll()
        finder.js("window.__vdCap && (__vdCap.stop(), __vdCap.setGain(1))")
        engine.stop()
        status = ""
        syncPanel(lineText: "")
    }

    func toggle() { active ? stop() : start() }

    func selectSource(_ choice: SubtitleSourceChoice) {
        sourceChoice = choice
        if choice == .screenOCR { screenHintDismissed = true }
        warning = nil
        engine.stop()
        engine.setLines([])
        pendingCues.removeAll()
        seenCueKeys.removeAll()
        prepared = false
        canTranslate = false
        let emitter = liveOCR
        Task { await emitter.reset() }
        if active {
            startPipelineForCurrentSource()
        } else {
            start()
        }
        syncPanel(lineText: "")
    }

    func selectTrack(_ trackID: String) {
        selectedTrackID = trackID
        sourceChoice = .textSubtitles
        let escaped = trackID.replacingOccurrences(of: "'", with: "\\'")
        finder.js("window.__vdCap && __vdCap.selectTrack('\(escaped)')")
        selectSource(.textSubtitles)
    }

    func selectOCRLanguage(_ lang: OCRLanguageOption) {
        appState?.ocrLanguage = lang
        ocrLanguage = lang
        ocrDetectedLang = (lang == .auto) ? nil : lang.rawValue
        if active && (activeSource == .screenOCR || sourceChoice == .screenOCR) {
            selectSource(.screenOCR)
        }
    }

    func selectVoice(_ voiceID: String) {
        appState?.voiceIDs[target.rawValue] = voiceID
        VoiceLibrary.warmUp(voiceID, for: target)
        engine.preferredVoiceID = voiceID.isEmpty ? nil : voiceID
    }

    func setOriginalVolume(_ vol: Double) {
        appState?.origVolume = vol
        engine.originalLevel = Float(vol)
        muteWhileSpeaking = vol < 0.95
        appState?.ytMuteWhileSpeaking = muteWhileSpeaking
        if !muteWhileSpeaking {
            finder.js("window.__vdCap && __vdCap.setGain(1)")
        }
    }

    func setDubOffset(_ offset: Double) {
        appState?.dubOffset = offset
        engine.timingOffset = offset
    }

    func dismissScreenHint() {
        screenHintDismissed = true
    }

    func switchLanguage(_ newLang: DubLanguage) {
        guard newLang != target else { return }
        appState?.target = newLang
        target = newLang
        VoiceLibrary.warmUp(appState?.voiceIDs[newLang.rawValue], for: newLang)
        engine.stop()
        engine.setLines([])
        engine.language = newLang
        engine.preferredVoiceID = appState?.voiceIDs[newLang.rawValue].flatMap { $0.isEmpty ? nil : $0 }
        prepared = false
        canTranslate = false
        ocrPrepared = false
        ocrCanTranslate = false
        pendingCues.removeAll()
        seenCueKeys.removeAll()
        if active {
            status = "भाषा बदली (\(newLang.hindiName)) — सुन रहा हूँ…"
            startPipelineForCurrentSource()
        }
        syncPanel(lineText: "")
    }

    func setCaptionsVisible(_ on: Bool) {
        captionsVisible = on
        finder.js("window.__vdCap && __vdCap.setCaptions(\(on ? "true" : "false"))")
        syncPanel()
    }

    // MARK: Fullscreen transport (app-drawn controls for web videos)
    func transportTogglePlay() { finder.js("window.__vdCap && __vdCap.transport && __vdCap.transport('toggle', 0)") }
    func transportSeek(by seconds: Double) {
        transport.time = max(0, transport.time + seconds)
        finder.js("window.__vdCap && __vdCap.transport && __vdCap.transport('seekBy', \(seconds))")
    }
    func transportSeek(to seconds: Double) {
        let target = max(0, seconds)
        transport.time = target
        finder.js("window.__vdCap && __vdCap.transport && __vdCap.transport('seekTo', \(target))")
    }

    func setUserSpeed(_ speed: Float) {
        userSpeed = speed
        engine.userSpeed = speed
        finder.js("window.__vdCap && __vdCap.setUserSpeed(\(speed))")
        syncPanel()
    }

    func close() {
        stop()
        lineSub?.cancel()
        lineSub = nil
        engine.playback = nil
        engine.shutdown()
        translator.stop()
    }

    private func syncPanel(lineText: String? = nil) {
        let currentLine = lineText ?? (engine.current?.text ?? "")
        let payload: [String: Any] = [
            "on": active,
            "lang": target.rawValue,
            "captions": captionsVisible,
            "speed": userSpeed,
            "status": status,
            "line": currentLine
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload),
           let json = String(data: data, encoding: .utf8) {
            finder.js("window.__vdPanelSet && __vdPanelSet(\(json))")
        }
    }

    // MARK: - DubPlayback

    func setOriginalLevel(_ level: Float) {
        if muteWhileSpeaking {
            finder.js("window.__vdCap && __vdCap.setGain(\(level))")
        }
    }

    func setRate(_ rate: Float) {
        finder.js("window.__vdCap && __vdCap.setRate(\(rate))")
    }

    // MARK: - WebView On-Screen Vision OCR (`WKWebView.takeSnapshot(configuration:)` ~3 fps)

    private func effectiveVideoRect(in webView: WKWebView) -> CGRect {
        if videoRect.width >= 80 && videoRect.height >= 60 {
            return videoRect
        }
        let b = webView.bounds
        return CGRect(x: 0, y: 0, width: b.width, height: min(b.height, max(180, b.width * 9.0 / 16.0)))
    }

    private func startBackgroundWebScreenProbe(gen: Int) {
        screenProbeTask?.cancel()
        screenProbeTask = nil
        guard !isInFullScreen, ocrTask == nil else { return }
        screenSubtitlesAlsoFound = false
        let ocrLang = ocrLanguage
        screenProbeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if gen == self.sessionGen { self.screenProbeTask = nil } }
            var hits = 0
            for _ in 0..<8 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, gen == self.sessionGen, self.active, self.activeSource == .textSubtitles, !self.isInFullScreen, self.ocrTask == nil else { return }
                guard self.isVideoPlaying, let wv = self.finder.webView else { continue }
                let vr = self.effectiveVideoRect(in: wv)
                guard let snap = await WebViewOCRSampler.captureBand(
                    webView: wv, videoRect: vr, topFraction: 0.70, heightFraction: 0.30
                ) else { continue }
                let excluded = WebViewOCRSampler.mapOverlayRects(
                    self.overlayRects,
                    bandRectInWebView: snap.bandRectInWebView,
                    imageWidth: snap.cgImage.width,
                    imageHeight: snap.cgImage.height
                )
                let found = await Task.detached(priority: .utility) { () -> Bool in
                    guard let extracted = VisionOCR.extractRGBA(from: snap.cgImage) else { return false }
                    var rgba = extracted.bytes
                    let bw = extracted.width
                    let bh = extracted.height
                    if !excluded.isEmpty {
                        VisionOCR.maskOutRects(excluded, in: &rgba, width: bw, height: bh)
                    }
                    var mask = OCRCore.buildTextMask(rgba: rgba, width: bw, height: bh, frameHeight: snap.fullVideoHeightPixels, mode: .outlined)
                    OCRCore.cleanMaskRows(&mask, minRowPixels: max(6, bw / 130), minLineH: max(6, bh / 35))
                    guard mask.count >= max(32, (bw * bh) / 4200),
                          let ocrImg = OCRCore.maskToOcrCGImage(mask, rgba: rgba) else { return false }
                    if let res = VisionOCR.recognize(cgImage: ocrImg, language: ocrLang, detectedLanguage: nil, quality: .accurate) {
                        let words = res.text.split(whereSeparator: { $0.isWhitespace }).count
                        return words >= 2 || OCRCore.containsCJK(res.text)
                    }
                    return false
                }.value
                guard !Task.isCancelled, gen == self.sessionGen else { return }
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

    private func startWebOCRLoop(gen: Int) {
        screenProbeTask?.cancel()
        screenProbeTask = nil
        ocrTask?.cancel()
        let ocrLang = ocrLanguage
        ocrTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.liveOCR.reset()
            var frameCount = 0
            while !Task.isCancelled && gen == self.sessionGen && self.active && self.activeSource == .screenOCR {
                if self.isVideoPlaying, let wv = self.finder.webView {
                    let vr = self.effectiveVideoRect(in: wv)
                    let tNow = self.lastTickTime
                    if let snap = await WebViewOCRSampler.captureBand(
                        webView: wv, videoRect: vr, topFraction: 0.70, heightFraction: 0.30
                    ) {
                        let excluded = WebViewOCRSampler.mapOverlayRects(
                            self.overlayRects,
                            bandRectInWebView: snap.bandRectInWebView,
                            imageWidth: snap.cgImage.width,
                            imageHeight: snap.cgImage.height
                        )
                        let res = await self.liveOCR.processBandImage(
                            snap.cgImage,
                            fullFrameHeight: snap.fullVideoHeightPixels,
                            at: tNow,
                            isTop: false,
                            ocrLanguage: ocrLang,
                            detectedLanguage: self.ocrDetectedLang,
                            quality: .fast,
                            excludedRects: excluded
                        )
                        guard !Task.isCancelled, gen == self.sessionGen else { break }
                        if let cue = res.cue {
                            await self.ingestWebOCRCue(cue, inferredLang: res.detectedLanguage, gen: gen)
                        } else if frameCount % 2 == 0,
                                  let topSnap = await WebViewOCRSampler.captureBand(
                                    webView: wv, videoRect: vr, topFraction: 0.0, heightFraction: 0.20
                                  ) {
                            let topExcl = WebViewOCRSampler.mapOverlayRects(
                                self.overlayRects,
                                bandRectInWebView: topSnap.bandRectInWebView,
                                imageWidth: topSnap.cgImage.width,
                                imageHeight: topSnap.cgImage.height
                            )
                            let topRes = await self.liveOCR.processBandImage(
                                topSnap.cgImage,
                                fullFrameHeight: topSnap.fullVideoHeightPixels,
                                at: tNow,
                                isTop: true,
                                ocrLanguage: ocrLang,
                                detectedLanguage: self.ocrDetectedLang,
                                quality: .fast,
                                excludedRects: topExcl
                            )
                            guard !Task.isCancelled, gen == self.sessionGen else { break }
                            if let topCue = topRes.cue {
                                await self.ingestWebOCRCue(topCue, inferredLang: topRes.detectedLanguage, gen: gen)
                            }
                        }
                    }
                    frameCount += 1
                }
                try? await Task.sleep(nanoseconds: 330_000_000) // ~3 fps
            }
        }
    }

    private func ingestWebOCRCue(_ cue: OCRCue, inferredLang: String?, gen: Int) async {
        guard active, gen == sessionGen, !Task.isCancelled, activeSource == .screenOCR else { return }
        guard let cleaned = SubtitleTextCleaner.cleanSDH(cue.text), !cleaned.isEmpty else { return }

        let now = lastTickTime
        if cleaned.isTagOnly {
            engine.append([DubLine(
                id: nextID,
                start: now,
                end: now + 2.2,
                source: cleaned.displayText,
                text: cleaned.displayText,
                pitch: nil,
                speakable: false
            )])
            nextID += 1
            return
        }

        let speech = cleaned.speechText
        if ocrDetectedLang == nil {
            ocrDetectedLang = inferredLang ?? LangUtil.infer(fromText: speech)
        }
        let src = ocrDetectedLang ?? "en"
        if !ocrPrepared {
            ocrPrepared = true
            if LangUtil.same(src, target.rawValue) {
                ocrCanTranslate = false
            } else {
                ocrCanTranslate = await translator.prepare(
                    source: LangUtil.appleLanguage(fromWhisper: src, sampleText: speech),
                    target: target.localeLanguage
                )
            }
        }
        guard active, gen == sessionGen, !Task.isCancelled else { return }

        var out = speech
        if ocrCanTranslate {
            out = (try? await translator.translate([speech]))?.first ?? speech
        }
        guard active, gen == sessionGen, !Task.isCancelled else { return }
        if target == .hi && hinglish {
            out = await Hinglish.shared.convertAsync(out, english: LangUtil.same(src, "en") ? speech : nil)
        }
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let dur = max(1.8, Double(trimmed.count) / max(8.0, target.charsPerSecond))
        engine.append([DubLine(
            id: nextID,
            start: max(0, lastTickTime),
            end: max(0, lastTickTime) + dur,
            source: cleaned.displayText,
            text: trimmed,
            pitch: nil,
            speakable: true
        )])
        nextID += 1
        engine.tick(time: lastTickTime, playing: isVideoPlaying)
    }

    // MARK: - Incoming JS Messages

    private func handle(_ m: [String: Any]) {
        switch m["type"] as? String {
        case "tracks":
            if let arr = m["tracks"] as? [[String: Any]] {
                let parsed: [SubtitleTrackOption] = arr.compactMap { d in
                    guard let id = d["id"] as? String, !id.isEmpty else { return nil }
                    let title = (d["title"] as? String) ?? id
                    let lang = d["lang"] as? String
                    return SubtitleTrackOption(id: id, title: title, language: lang, isImageTrack: false)
                }
                if parsed != availableTracks {
                    availableTracks = parsed
                }
            }

        case "tick":
            let t = (m["t"] as? NSNumber)?.doubleValue ?? 0
            let playing = (m["playing"] as? Bool) ?? false
            let hasCap = (m["hasCaptions"] as? Bool) ?? false
            let src = m["src"] as? String ?? ""
            transport.update(time: t, duration: (m["d"] as? NSNumber)?.doubleValue ?? 0, playing: playing, ad: false)

            if let vr = m["videoRect"] as? [String: Any],
               let x = (vr["x"] as? NSNumber)?.doubleValue,
               let y = (vr["y"] as? NSNumber)?.doubleValue,
               let w = (vr["w"] as? NSNumber)?.doubleValue,
               let h = (vr["h"] as? NSNumber)?.doubleValue,
               w > 40, h > 40 {
                videoRect = CGRect(x: x, y: y, width: w, height: h)
            }
            if let ovs = m["overlayRects"] as? [[String: Any]] {
                overlayRects = ovs.compactMap { d in
                    guard let x = (d["x"] as? NSNumber)?.doubleValue,
                          let y = (d["y"] as? NSNumber)?.doubleValue,
                          let w = (d["w"] as? NSNumber)?.doubleValue,
                          let h = (d["h"] as? NSNumber)?.doubleValue,
                          w > 2, h > 2 else { return nil }
                    return CGRect(x: x, y: y, width: w, height: h)
                }
            }

            if !src.isEmpty && !lastSrc.isEmpty && src != lastSrc {
                engine.setLines([])
                prepared = false
                ocrPrepared = false
                pendingCues.removeAll()
                seenCueKeys.removeAll()
                screenSubtitlesAlsoFound = false
                let emitter = liveOCR
                Task { await emitter.reset() }
            } else if lastTickTime > 0 && abs(t - lastTickTime) > 2.2 {
                seenCueKeys.removeAll()
                engine.seek(to: t)
                let emitter = liveOCR
                Task { await emitter.reset() }
            }
            if !src.isEmpty { lastSrc = src }
            lastTickTime = t
            isVideoPlaying = playing
            if hasCap && !captions {
                captions = true
                if active && sourceChoice == .auto && activeSource != .textSubtitles {
                    // Page captions just became available in Auto mode -> prefer Source 1 over OCR!
                    let hadScreen = (activeSource == .screenOCR && !engine.lines.isEmpty)
                    ocrTask?.cancel(); ocrTask = nil
                    autoFallbackTask?.cancel(); autoFallbackTask = nil
                    activeSource = .textSubtitles
                    if hadScreen { screenSubtitlesAlsoFound = true }
                    status = "सबटाइटल मिल गए — \(target.hindiName) डब चालू"
                    startBackgroundWebScreenProbe(gen: sessionGen)
                    syncPanel()
                }
            }
            if active {
                engine.tick(time: t, playing: playing)
            }

        case "capmode":
            if let l = m["lang"] as? String, !l.isEmpty { capLang = l }
            captions = true
            warning = nil
            if active && sourceChoice != .screenOCR && sourceChoice != .whisper {
                if activeSource == .screenOCR {
                    ocrTask?.cancel(); ocrTask = nil
                    if !engine.lines.isEmpty { screenSubtitlesAlsoFound = true }
                }
                autoFallbackTask?.cancel(); autoFallbackTask = nil
                activeSource = .textSubtitles
                status = "सबटाइटल मिल गए — \(target.hindiName) डब हो रहा है…"
                startBackgroundWebScreenProbe(gen: sessionGen)
                syncPanel()
            }

        case "cue":
            captions = true
            if active && sourceChoice != .screenOCR && sourceChoice != .whisper {
                if activeSource != .textSubtitles {
                    ocrTask?.cancel(); ocrTask = nil
                    autoFallbackTask?.cancel(); autoFallbackTask = nil
                    activeSource = .textSubtitles
                    startBackgroundWebScreenProbe(gen: sessionGen)
                }
                enqueueCue(m)
            }

        case "capfail":
            if !captions && sourceChoice == .textSubtitles {
                warning = "इस वीडियो में पेज सबटाइटल नहीं मिले — स्रोत बदलकर 'स्क्रीन पर लिखे सबटाइटल' चुनें या डाउनलोड करके डब करें।"
            }

        case "nativeFullscreenEnded":
            try? AVAudioSessionHelper.activate()
            engine.handleAudioSessionOrEngineRecovered()

        case "panel":
            switch m["action"] as? String {
            case "toggle":
                toggle()
            case "lang":
                if let code = m["lang"] as? String, let lang = DubLanguage(rawValue: code) {
                    switchLanguage(lang)
                }
            case "captions":
                let flag = (m["on"] as? Bool) ?? !captionsVisible
                setCaptionsVisible(flag)
            case "speed":
                if let r = (m["rate"] as? NSNumber)?.floatValue {
                    setUserSpeed(r)
                }
            case "pick":
                finder.pickVideo()
            default:
                break
            }

        default:
            break
        }
    }

    private struct ParsedCueItem {
        let rawStart: Double
        let rawEnd: Double
        let displayText: String
        let speechText: String
        let speakable: Bool
        let effectiveSrc: String
    }

    private func processCueBatch(_ batch: [[String: Any]], gen: Int) async {
        guard active, gen == sessionGen, !Task.isCancelled else { return }
        let nowDate = Date()
        seenCueKeys = seenCueKeys.filter { nowDate.timeIntervalSince($0.value) < 90 }

        var valid: [ParsedCueItem] = []
        for m in batch {
            guard let rawText = (m["text"] as? String),
                  let cleaned = SubtitleTextCleaner.cleanSRTorVTT(rawText),
                  !cleaned.isEmpty else { continue }
            let rawStart = (m["start"] as? NSNumber)?.doubleValue ?? lastTickTime
            let rawEnd = (m["end"] as? NSNumber)?.doubleValue ?? (rawStart + 3.0)
            if rawEnd < lastTickTime - 0.5 { continue }

            let dedupeKey = "\(Int((rawStart * 2).rounded()))|\(cleaned.displayText)"
            if seenCueKeys[dedupeKey] != nil { continue }
            seenCueKeys[dedupeKey] = nowDate

            let rawLang = (m["lang"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? capLang
            let normalizedSrc = LangUtil.base(rawLang)
            let sample = cleaned.speechText.isEmpty ? cleaned.displayText : cleaned.speechText
            let effectiveSrc = normalizedSrc.isEmpty ? LangUtil.infer(fromText: sample) : normalizedSrc
            valid.append(ParsedCueItem(
                rawStart: rawStart,
                rawEnd: rawEnd,
                displayText: cleaned.displayText,
                speechText: cleaned.speechText,
                speakable: !cleaned.isTagOnly,
                effectiveSrc: effectiveSrc
            ))
        }
        guard !valid.isEmpty else { return }

        let speakableIndices = valid.indices.filter { valid[$0].speakable && !valid[$0].speechText.isEmpty }
        if !prepared, let firstSpIdx = speakableIndices.first {
            let firstItem = valid[firstSpIdx]
            status = "डब तैयार हो रहा है…"
            syncPanel()
            if LangUtil.same(firstItem.effectiveSrc, target.rawValue) {
                canTranslate = false
            } else {
                let srcLocale = LangUtil.appleLanguage(fromWhisper: firstItem.effectiveSrc, sampleText: firstItem.speechText)
                canTranslate = await translator.prepare(source: srcLocale, target: target.localeLanguage)
                if !canTranslate {
                    warning = "इस भाषा का सीधा अनुवाद उपलब्ध नहीं है — मूल सबटाइटल पढ़ रहा हूँ।"
                }
            }
            guard active, gen == sessionGen, !Task.isCancelled else { return }
            prepared = true
            status = "सबटाइटल से \(target.hindiName) डब चल रहा है"
            syncPanel()
        }

        guard active, gen == sessionGen, !Task.isCancelled else { return }

        var translatedMap: [Int: String] = [:]
        if !speakableIndices.isEmpty {
            var texts = speakableIndices.map { valid[$0].speechText }
            if canTranslate {
                do {
                    let translated = try await translator.translate(texts)
                    if translated.count == texts.count {
                        texts = zip(texts, translated).map { orig, tr in tr.isEmpty ? orig : tr }
                    }
                } catch is CancellationError {
                    return
                } catch {
                    warning = "अनुवाद में देरी (\(error.localizedDescription)) — मूल लाइन बोल रहा हूँ।"
                }
            }
            guard active, gen == sessionGen, !Task.isCancelled else { return }
            if target == .hi && hinglish {
                let batch = speakableIndices.enumerated().map { pos, idx -> (hindi: String, english: String?) in
                    let item = valid[idx]
                    let raw = pos < texts.count ? texts[pos] : item.speechText
                    return (raw, LangUtil.same(item.effectiveSrc, "en") ? item.speechText : nil)
                }
                texts = await Hinglish.shared.convertBatch(batch)
                guard active, gen == sessionGen, !Task.isCancelled else { return }
            }
            for (pos, idx) in speakableIndices.enumerated() {
                let item = valid[idx]
                let out = pos < texts.count ? texts[pos] : item.speechText
                translatedMap[idx] = out.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        var built: [DubLine] = []
        let now = lastTickTime
        for (i, item) in valid.enumerated() {
            let alignedStart = item.rawStart < now - 0.8 ? max(item.rawStart, now - 0.1) : item.rawStart
            if item.speakable {
                let trimmedOut = translatedMap[i] ?? item.speechText
                guard !trimmedOut.isEmpty else { continue }
                let minDuration = max(1.8, Double(trimmedOut.count) / max(8.0, target.charsPerSecond))
                let alignedEnd = max(item.rawEnd, alignedStart + minDuration)
                built.append(DubLine(id: nextID, start: alignedStart, end: alignedEnd, source: item.displayText, text: trimmedOut, pitch: nil, speakable: true))
                nextID += 1
            } else {
                let alignedEnd = max(item.rawEnd, alignedStart + 2.0)
                built.append(DubLine(id: nextID, start: alignedStart, end: alignedEnd, source: item.displayText, text: item.displayText, pitch: nil, speakable: false))
                nextID += 1
            }
        }

        guard !built.isEmpty else { return }
        engine.append(built)
        if active {
            engine.tick(time: lastTickTime, playing: isVideoPlaying)
        }
    }
}

// MARK: - Web Tab View (Bottom Tab Bar: "वेब") & WebBrowserView

struct WebTabView: View {
    @AppStorage("lastWebTabURL") private var savedURLString = "https://archive.org/details/movies"

    private var initialURL: URL {
        URL(string: savedURLString) ?? URL(string: "https://archive.org/details/movies")!
    }

    var body: some View {
        WebBrowserView(url: initialURL, embeddedInTab: true) { visited in
            savedURLString = visited.absoluteString
        }
    }
}

struct WebBrowserView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var finder: WebFinder
    @StateObject private var live: WebLiveDubSession
    var embeddedInTab: Bool = false
    var onURLChanged: ((URL) -> Void)? = nil

    @State private var addressInput = ""
    @FocusState private var addressFocused: Bool
    @State private var showLinkField = false
    @State private var manualDownloadLink = ""
    @State private var isFullScreen = false
    @State private var fsShowControls = true
    @State private var orbPanelOpen = false
    @State private var fsHideTask: Task<Void, Never>?

    private var detectedManualYouTubeID: String? {
        LinkRouter.normalize(manualDownloadLink).flatMap(LinkRouter.youtubeID)
    }

    private static let quickSites: [(title: String, url: String, isYouTube: Bool)] = [
        ("YouTube", "https://m.youtube.com", false),
        ("TED Talks", "https://www.ted.com/talks", false),
        ("Archive Movies", "https://archive.org/details/movies", false),
        ("Wikimedia", "https://commons.wikimedia.org/wiki/Category:Videos", false)
    ]

    init(url: URL, embeddedInTab: Bool = false, onURLChanged: ((URL) -> Void)? = nil) {
        let f = WebFinder(start: url)
        _finder = StateObject(wrappedValue: f)
        _live = StateObject(wrappedValue: WebLiveDubSession(finder: f))
        self.embeddedInTab = embeddedInTab
        self.onURLChanged = onURLChanged
        _addressInput = State(initialValue: url.absoluteString)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isFullScreen {
                addressBar
                if embeddedInTab {
                    quickSitesRow
                }
            }

            ZStack(alignment: .topLeading) {
                WebViewHost { finder.makeWebView() }
                    .ignoresSafeArea(edges: isFullScreen ? .all : [])

                // Small visible live dub status pill + source badge (+ optional debug lag overlay)
                if live.active && !isFullScreen {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            DubStatusPill(
                                engine: live.engine,
                                dubEnabled: live.active,
                                waitingForDub: live.active && live.activeSource == .none && live.engine.lines.isEmpty,
                                targetLanguage: state.target
                            )
                            if live.activeSource != .none {
                                SourceBadgeView(activeSource: live.activeSource)
                            }
                        }
                        if state.showDubLag {
                            DubLagOverlay(engine: live.engine)
                        }
                    }
                    .padding(10)
                    .allowsHitTesting(false)
                }

                if isFullScreen {
                    webFullScreenOverlay
                }
            }

            if !isFullScreen {
                InlineSubtitleSourceBar(
                    sourceChoice: live.sourceChoice,
                    activeSource: live.activeSource,
                    availableTracks: live.availableTracks,
                    selectedTrackID: live.selectedTrackID,
                    ocrLanguage: state.ocrLanguage,
                    supportsWhisper: false,
                    showScreenHint: live.showScreenHint,
                    onSelectSource: { live.selectSource($0) },
                    onSelectTrack: { live.selectTrack($0) },
                    onSelectOCRLanguage: { live.selectOCRLanguage($0) },
                    onSwitchToScreen: { live.selectSource(.screenOCR) },
                    onDismissHint: { live.dismissScreenHint() }
                )

                if live.active {
                    DubStrip(
                        engine: live.engine,
                        status: live.status,
                        warning: live.warning ?? finder.pickWarning,
                        captionMode: state.captionMode,
                        activeSource: live.activeSource
                    )
                } else if let warn = finder.pickWarning ?? live.warning {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill").foregroundStyle(Theme.gold)
                        Text(warn).font(.caption).lineSpacing(2).foregroundStyle(Theme.gold)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Theme.card)
                }

                bottomControls
            }
        }
        .background(isFullScreen ? Color.black.ignoresSafeArea() : Theme.deep.ignoresSafeArea())
        .translationHost(live.translator)
        .navigationTitle(embeddedInTab ? "" : (finder.title.isEmpty ? (finder.currentPageURL.host ?? "वेब") : finder.title))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isFullScreen ? .hidden : .visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .onChange(of: isFullScreen) { _, fs in
            if embeddedInTab { withAnimation(.easeOut(duration: 0.2)) { state.immersiveTab = fs } }
        }
        .statusBarHidden(isFullScreen)
        .toolbar {
            if !embeddedInTab {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    LanguageMenu {
                        live.switchLanguage(state.target)
                    }
                    Button {
                        enterWebFullScreen()
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .frame(minWidth: 36, minHeight: 44)
                    }
                    .accessibilityLabel("Fullscreen")
                }
            }
        }
        .keepScreenAwake()
        .onChange(of: orbPanelOpen) { _, open in
            if !open && isFullScreen { scheduleHideWebFS() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            if isFullScreen && UIDevice.current.orientation == .portrait && !orbPanelOpen {
                exitWebFullScreen()
            } else {
                live.engine.reassertDuckNow()
            }
        }
        .onAppear {
            live.configure(state: state)
            finder.onFullscreenRequest = { enter in
                if let enter {
                    if enter { enterWebFullScreen() } else { exitWebFullScreen() }
                } else {
                    if isFullScreen { exitWebFullScreen() } else { enterWebFullScreen() }
                }
            }
        }
        .onDisappear {
            if embeddedInTab { state.immersiveTab = false }
            fsHideTask?.cancel()
            fsHideTask = nil
            if isFullScreen {
                OrientationHelper.setFullScreen(false)
            }
            finder.onFullscreenRequest = nil
            if !embeddedInTab {
                live.close()
                finder.close()
            } else {
                live.stop()
            }
        }
        .onChange(of: finder.currentPageURL) { _, newURL in
            if !addressFocused {
                addressInput = newURL.absoluteString
            }
            onURLChanged?(newURL)
        }
        .onChange(of: finder.youtubeID) { _, id in
            if let id { state.path.append(.youtube(id)); finder.youtubeID = nil }
        }
        .onChange(of: finder.extractedBlobFile) { _, fileURL in
            if let fileURL {
                finder.extractedBlobFile = nil
                state.libraryVersion += 1
                state.selectedTab = .videos
                state.path.append(.local(fileURL))
            }
        }
    }

    private var addressBar: some View {
        HStack(spacing: 6) {
            Button { finder.goBack() } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(finder.canGoBack ? .white : .white.opacity(0.3))
                    .frame(width: 40, height: 44)
            }
            .disabled(!finder.canGoBack)

            Button { finder.goForward() } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(finder.canGoForward ? .white : .white.opacity(0.3))
                    .frame(width: 36, height: 44)
            }
            .disabled(!finder.canGoForward)

            HStack(spacing: 6) {
                Image(systemName: finder.isLoading ? "arrow.clockwise" : "globe")
                    .font(.caption)
                    .foregroundStyle(Theme.accent)
                TextField("वेबसाइट या वीडियो खोजें / URL डालें", text: $addressInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .focused($addressFocused)
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .onSubmit { submitAddress() }

                if !addressInput.isEmpty && addressFocused {
                    Button { addressInput = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.5))
                            .frame(width: 28, height: 28)
                    }
                } else {
                    Button {
                        if let clip = UIPasteboard.general.string {
                            addressInput = clip
                            submitAddress()
                        }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .font(.caption)
                            .foregroundStyle(Theme.accent)
                            .frame(width: 32, height: 32)
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 40)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 11))

            if embeddedInTab {
                Menu {
                    Picker("भाषा", selection: Binding(
                        get: { state.target },
                        set: { live.switchLanguage($0) }
                    )) {
                        ForEach(DubLanguage.allCases) { l in Text("\(l.name) — \(l.hindiName)").tag(l) }
                    }
                } label: {
                    Text(state.target.name)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 8)
                        .frame(minHeight: 44)
                }

                Button { enterWebFullScreen() } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 44)
                }
                .accessibilityLabel("Fullscreen")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Theme.deep)
    }

    private var quickSitesRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Self.quickSites, id: \.title) { site in
                    Button {
                        addressFocused = false
                        addressInput = site.url
                        finder.navigate(to: site.url)
                    } label: {
                        Text(site.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 34)
                            .background(Theme.card, in: Capsule())
                            .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
        }
        .background(Theme.deep)
    }

    private func submitAddress() {
        addressFocused = false
        let raw = addressInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        if let direct = LinkRouter.normalize(raw) {
            if let yt = LinkRouter.youtubeID(direct) {
                state.presentYouTubeChoice(yt)
                return
            }
            if MediaFormat.allPlayableExtensions.contains(direct.pathExtension.lowercased()) || Downloader.looksLikeHLS(direct) {
                state.path.append(.download(direct))
                return
            }
        }
        finder.navigate(to: raw)
    }

    private func enterWebFullScreen() {
        guard !isFullScreen else {
            live.setFullScreenState(true)
            return
        }
        withAnimation(.easeOut(duration: 0.18)) {
            isFullScreen = true
            fsShowControls = true
        }
        live.setFullScreenState(true)
        OrientationHelper.setFullScreen(true)
        scheduleHideWebFS()
    }

    private func exitWebFullScreen() {
        guard isFullScreen else { return }
        orbPanelOpen = false
        withAnimation(.easeOut(duration: 0.18)) {
            isFullScreen = false
        }
        live.setFullScreenState(false)
        OrientationHelper.setFullScreen(false)
    }

    private var bottomControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 1. Live subtitle dub toggle
            HStack(spacing: 8) {
                if live.active {
                    Button { live.stop() } label: {
                        Label("लाइव डब बंद करें", systemImage: "stop.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.accent)
                } else {
                    Button { live.start() } label: {
                        Label(
                            live.captions
                                ? "लाइव \(state.target.hindiName) डब चालू करें (सबटाइटल तैयार)"
                                : "लाइव \(state.target.hindiName) डब (सबटाइटल से)",
                            systemImage: "captions.bubble.fill"
                        )
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .foregroundStyle(Theme.onAccent)
                }
            }

            // 2. Tap-to-pick + Download chosen video row
            HStack(spacing: 8) {
                Button {
                    finder.pickVideo()
                } label: {
                    Label(finder.picked ? "वीडियो चुना ✓ (बदलें)" : "वीडियो चुनें (टैप)", systemImage: "hand.tap.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
                .tint(Theme.accent)

                Button {
                    triggerDownloadChosenVideo()
                } label: {
                    if finder.extractingBlob {
                        HStack(spacing: 6) {
                            ProgressView().tint(.white)
                            Text("सेव हो रहा है…")
                        }
                        .frame(maxWidth: .infinity, minHeight: 36)
                    } else {
                        Label(
                            finder.picked ? "चुनी हुई डाउनलोड करें" : "डाउनलोड और डब",
                            systemImage: "arrow.down.circle.fill"
                        )
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(finder.videos.isEmpty && !finder.hasBlobUrl ? Theme.elevated : Theme.accent)
                .foregroundStyle(finder.videos.isEmpty && !finder.hasBlobUrl ? .white.opacity(0.75) : Theme.onAccent)
                .disabled(finder.extractingBlob)
            }

            if finder.picked {
                HStack {
                    Text(finder.videos.first.map { "चुना गया: \($0.lastPathComponent.isEmpty ? ($0.host ?? "वीडियो") : $0.lastPathComponent)" }
                         ?? "चुना गया वीडियो (स्ट्रीम)")
                        .font(.caption2)
                        .foregroundStyle(Theme.accent)
                        .lineLimit(1)
                    Spacer()
                    Button("पिक हटाएँ") { finder.clearPick() }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(minHeight: 32)
                }
            }

            // 3. Expandable paste-a-link direct download box
            DisclosureGroup(isExpanded: $showLinkField) {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("YouTube, MP4, MKV, M3U8 या पेज URL", text: $manualDownloadLink)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.go)
                            .onSubmit(submitManualLink)
                            .font(.footnote)
                            .padding(10)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                        Button {
                            if let clip = UIPasteboard.general.string { manualDownloadLink = clip }
                        } label: {
                            Image(systemName: "doc.on.clipboard")
                                .frame(width: 44, height: 44)
                                .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                        }
                        if detectedManualYouTubeID == nil {
                            Button("डाउनलोड") {
                                startManualLinkDownload()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                            .foregroundStyle(Theme.onAccent)
                            .font(.footnote.weight(.bold))
                            .frame(minHeight: 44)
                            .disabled(manualDownloadLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    if let yt = detectedManualYouTubeID {
                        HStack(spacing: 8) {
                            Button {
                                manualDownloadLink = ""
                                state.openYouTubePlayer(yt)
                            } label: {
                                Label("देखें और डब करें", systemImage: "play.fill")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity, minHeight: 42)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                            .foregroundStyle(Theme.onAccent)

                            Button {
                                manualDownloadLink = ""
                                state.presentYouTubeDownload(yt)
                            } label: {
                                Label("डाउनलोड", systemImage: "arrow.down.circle.fill")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity, minHeight: 42)
                            }
                            .buttonStyle(.bordered)
                            .tint(Theme.accent)
                        }
                    }
                }
                .padding(.top, 6)
            } label: {
                Label("लिंक पेस्ट करके डाउनलोड करें", systemImage: "link.badge.plus")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(minHeight: 36)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.deep)
    }

    private var webFullScreenOverlay: some View {
        ZStack {
            FullscreenTapLayer(
                transport: live.transport,
                onSingleTap: {
                    withAnimation(.easeOut(duration: 0.18)) { fsShowControls.toggle() }
                    if fsShowControls { scheduleHideWebFS() }
                },
                onDoubleTap: { leftSide in
                    live.transportSeek(by: leftSide ? -10 : 10)
                    fsShowControls = true
                    scheduleHideWebFS()
                }
            )

            // Top-edge swipe-down gesture to exit fullscreen cleanly
            VStack {
                Color.clear
                    .frame(height: 44)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 24)
                            .onEnded { val in
                                if val.translation.height > 48 && abs(val.translation.height) > abs(val.translation.width) {
                                    exitWebFullScreen()
                                }
                            }
                    )
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.18)) { fsShowControls.toggle() }
                        if fsShowControls { scheduleHideWebFS() }
                    }
                Spacer()
            }

            // Top-left exit fullscreen pill + source badge + debug lag overlay + tappable screen hint
            if fsShowControls {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Button {
                            exitWebFullScreen()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.down.right.and.arrow.up.left")
                                Text("वापस")
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(.black.opacity(0.68), in: Capsule())
                        }
                        if live.active && live.activeSource != .none {
                            SourceBadgeView(activeSource: live.activeSource)
                        }
                        if live.active && state.showDubLag {
                            DubLagOverlay(engine: live.engine)
                        }
                        Spacer()
                    }
                    if live.showScreenHint {
                        ScreenSubtitlesHintPill(
                            onSwitch: {
                                live.selectSource(.screenOCR)
                                scheduleHideWebFS()
                            },
                            onDismiss: {
                                live.dismissScreenHint()
                                scheduleHideWebFS()
                            }
                        )
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }

            LiveCaptionOverlay(
                engine: live.engine,
                mode: state.captionMode,
                dubEnabled: live.active,
                bottomPadding: fsShowControls ? 104 : 28
            )
            .allowsHitTesting(false)

            FullscreenTransportControls(
                transport: live.transport,
                visible: fsShowControls && !orbPanelOpen,
                captionsOn: state.captionMode != .off,
                speed: live.userSpeed,
                captionMode: state.captionMode,
                onTogglePlay: { live.transportTogglePlay() },
                onSeekBy: { live.transportSeek(by: $0) },
                onSeekTo: { live.transportSeek(to: $0) },
                onToggleCaptions: {
                    state.captionMode = (state.captionMode == .off) ? .translated : .off
                },
                onSelectSpeed: { live.setUserSpeed($0) },
                onSelectCaptionMode: { state.captionMode = $0 },
                onExitFullScreen: { exitWebFullScreen() },
                onInteract: { scheduleHideWebFS() }
            )

            FullscreenAssistantOrb(
                controlsVisible: true,
                panelOpen: $orbPanelOpen,
                sourceChoice: live.sourceChoice,
                activeSource: live.activeSource,
                availableTracks: live.availableTracks,
                selectedTrackID: live.selectedTrackID,
                supportsWhisper: false,
                showScreenHint: live.showScreenHint,
                onSelectSource: { live.selectSource($0) },
                onSelectTrack: { live.selectTrack($0) },
                onDismissScreenHint: { live.dismissScreenHint() },
                onSelectOCRLanguage: { live.selectOCRLanguage($0) },
                dubEnabled: live.active,
                onToggleDub: { wantOn in
                    if wantOn != live.active { live.toggle() }
                },
                dubLanguage: state.target,
                onSelectLanguage: { newLang in
                    live.switchLanguage(newLang)
                },
                onSelectVoice: { live.selectVoice($0) },
                captionMode: state.captionMode,
                onSelectCaptionMode: { mode in
                    state.captionMode = mode
                    live.setCaptionsVisible(mode != .off)
                },
                origVolume: state.origVolume,
                onChangeOrigVolume: { live.setOriginalVolume($0) },
                dubOffset: state.dubOffset,
                onChangeDubOffset: { live.setDubOffset($0) },
                playbackSpeed: live.userSpeed,
                onSelectSpeed: { live.setUserSpeed($0) },
                statusText: !live.status.isEmpty ? live.status : (live.active ? "सुन रहा हूँ…" : "डब बंद"),
                onCloseFullScreen: {
                    exitWebFullScreen()
                },
                onQuickDownload: {
                    exitWebFullScreen()
                    triggerDownloadChosenVideo()
                },
                onInteract: {
                    fsShowControls = true
                    scheduleHideWebFS()
                }
            )
        }
    }

    private func scheduleHideWebFS() {
        fsHideTask?.cancel()
        fsHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, !orbPanelOpen else { return }
            withAnimation(.easeOut(duration: 0.2)) { fsShowControls = false }
        }
    }

    private func triggerDownloadChosenVideo() {
        finder.rescan()
        if let chosenURL = finder.videos.first {
            Downloader.setReferer(finder.currentPageURL, for: chosenURL)
            state.path.append(.download(chosenURL))
            return
        }
        if finder.hasBlobUrl {
            finder.tryBlobDownload()
            return
        }
        if finder.onlyStreams {
            finder.pickWarning = "यह स्ट्रीम (MSE/DRM) सीधे फाइल के रूप में डाउनलोड नहीं हो सकती — ऊपर 'लाइव डब' इस्तेमाल करें या सीधा लिंक पेस्ट करें।"
        } else {
            finder.pickWarning = "पहले वीडियो को चलाएँ या “वीडियो चुनें (टैप)” दबाकर वीडियो पर टैप करें, फिर डाउनलोड दबाएँ।"
        }
    }

    private func submitManualLink() {
        guard let url = LinkRouter.normalize(manualDownloadLink) else {
            finder.pickWarning = "कृपया सही लिंक डालें (https://…)"
            return
        }
        manualDownloadLink = ""
        if let yt = LinkRouter.youtubeID(url) {
            state.presentYouTubeChoice(yt)
            return
        }
        Downloader.setReferer(finder.currentPageURL, for: url)
        state.path.append(.download(url))
    }

    private func startManualLinkDownload() {
        guard let url = LinkRouter.normalize(manualDownloadLink) else {
            finder.pickWarning = "कृपया सही लिंक डालें (https://…)"
            return
        }
        manualDownloadLink = ""
        if let yt = LinkRouter.youtubeID(url) {
            state.presentYouTubeDownload(yt)
            return
        }
        Downloader.setReferer(finder.currentPageURL, for: url)
        state.path.append(.download(url))
    }
}

// MARK: - Video Downloader (Direct Files + HLS .m3u8 + Webpage Video Discovery + Cookie Sync)

@MainActor
final class Downloader: NSObject, ObservableObject, URLSessionDownloadDelegate {
    private static var referers: [String: URL] = [:]

    static func setReferer(_ referer: URL?, for target: URL) {
        if referers.count > 80 { referers.removeAll() }
        if let referer { referers[target.absoluteString] = referer }
    }

    @Published var progress: Double = 0
    @Published var bytes: Int64 = 0
    @Published var statusText = "वीडियो डाउनलोड हो रहा है…"
    @Published var error: String?
    @Published var openInBrowserURL: URL?
    @Published var done: URL?

    private var session: URLSession?
    private var asyncTask: Task<Void, Never>?
    private var redirectedFromHTML = false
    let url: URL
    private let referer: URL?

    private static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    init(url: URL) {
        self.url = url
        self.referer = Self.referers[url.absoluteString]
    }

    func start() {
        guard session == nil && asyncTask == nil else { return }
        if LinkRouter.youtubeID(url) != nil {
            error = "YouTube वीडियो सीधे फाइल में डाउनलोड नहीं होते — कृपया इसे YouTube डब प्लेयर में खोलें।"
            return
        }
        asyncTask = Task { @MainActor [weak self] in
            await self?.beginDownload(targetURL: self?.url, customReferer: self?.referer)
        }
    }

    func cancel() {
        asyncTask?.cancel()
        asyncTask = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func makeConfiguredSession(delegate: URLSessionDelegate?) async -> URLSession {
        let cfg = URLSessionConfiguration.default
        cfg.httpShouldSetCookies = true
        cfg.httpCookieAcceptPolicy = .always
        let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { list in
                cont.resume(returning: list)
            }
        }
        for c in cookies {
            cfg.httpCookieStorage?.setCookie(c)
        }
        return URLSession(configuration: cfg, delegate: delegate, delegateQueue: .main)
    }

    private func buildRequest(for target: URL, referer: URL?) -> URLRequest {
        var req = URLRequest(url: target)
        req.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
        if let ref = referer ?? URL(string: "\(target.scheme ?? "https")://\(target.host ?? "")/") {
            req.setValue(ref.absoluteString, forHTTPHeaderField: "Referer")
        }
        return req
    }

    private func beginDownload(targetURL: URL?, customReferer: URL?) async {
        guard let targetURL else { return }
        error = nil
        progress = 0
        bytes = 0

        if Self.looksLikeHLS(targetURL) {
            await downloadHLS(playlistURL: targetURL, referer: customReferer)
            return
        }

        let s = await makeConfiguredSession(delegate: self)
        self.session = s
        let req = buildRequest(for: targetURL, referer: customReferer)
        s.downloadTask(with: req).resume()
    }

    nonisolated static func looksLikeHLS(_ u: URL) -> Bool {
        let p = u.path.lowercased()
        let q = (u.query ?? "").lowercased()
        return p.hasSuffix(".m3u8") || q.contains(".m3u8") || q.contains("format=m3u8")
    }

    // MARK: - URLSessionDownloadDelegate (Direct files & Webpage inspection)

    nonisolated func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite t: Int64) {
        MainActor.assumeIsolated {
            bytes = w
            progress = t > 0 ? Double(w) / Double(t) : 0
        }
    }

    nonisolated func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let httpStatus = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let mime = downloadTask.response?.mimeType?.lowercased() ?? ""
        let reqURL = downloadTask.currentRequest?.url ?? downloadTask.originalRequest?.url
        let suggested = downloadTask.response?.suggestedFilename

        if httpStatus < 200 || httpStatus >= 400 {
            MainActor.assumeIsolated {
                self.session?.finishTasksAndInvalidate()
                self.session = nil
                self.error = "डाउनलोड फेल हुआ (HTTP \(httpStatus))। लिंक या अनुमति जांचें।"
            }
            return
        }

        // Check if the downloaded payload is actually an HLS playlist or an HTML webpage!
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? Int64) ?? 0
        var headData = Data()
        if let fh = try? FileHandle(forReadingFrom: location) {
            headData = (try? fh.read(upToCount: 2048)) ?? Data()
            try? fh.close()
        }
        let headText = String(data: headData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if mime.contains("mpegurl") || headText.hasPrefix("#EXTM3U") {
            let playlistCopy = FileManager.default.temporaryDirectory.appendingPathComponent("vd_pl_\(UUID().uuidString).m3u8")
            try? FileManager.default.copyItem(at: location, to: playlistCopy)
            MainActor.assumeIsolated {
                guard let reqURL else { return }
                self.session?.invalidateAndCancel()
                self.session = nil
                self.asyncTask = Task { @MainActor [weak self] in
                    defer { try? FileManager.default.removeItem(at: playlistCopy) }
                    let text = (try? String(contentsOf: playlistCopy, encoding: .utf8)) ?? ""
                    await self?.downloadHLS(playlistURL: reqURL, preloadedText: text, referer: self?.referer)
                }
            }
            return
        }

        let isHTML = mime == "text/html" || mime == "application/xhtml+xml"
            || (fileSize < 1_500_000 && (headText.lowercased().hasPrefix("<!doctype html") || headText.lowercased().hasPrefix("<html")))
        if isHTML {
            let htmlData = (try? Data(contentsOf: location)) ?? headData
            let html = String(data: htmlData, encoding: .utf8) ?? String(data: htmlData, encoding: .isoLatin1) ?? ""
            MainActor.assumeIsolated {
                self.handleHTMLInsteadOfVideo(html: html, pageURL: reqURL ?? self.url)
            }
            return
        }

        let name = Downloader.fileName(for: suggested, url: reqURL, mimeType: mime)
        let downloadsFolder = VideoLibrary.folder(for: .downloads)
        var dest = downloadsFolder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dest.path) {
            let stem = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            dest = downloadsFolder.appendingPathComponent("\(stem)-\(Int(Date().timeIntervalSince1970)).\(ext)")
        }
        let result: Result<URL, Error>
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            result = .success(dest)
        } catch {
            result = .failure(error)
        }
        MainActor.assumeIsolated {
            self.session?.finishTasksAndInvalidate()
            self.session = nil
            switch result {
            case .success(let u): done = u
            case .failure(let e): error = e.localizedDescription
            }
        }
    }

    nonisolated func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        guard let e else { return }
        MainActor.assumeIsolated {
            self.session?.finishTasksAndInvalidate()
            self.session = nil
            if (e as NSError).code != NSURLErrorCancelled && self.done == nil && self.error == nil {
                self.error = e.localizedDescription
            }
        }
    }

    private func handleHTMLInsteadOfVideo(html: String, pageURL: URL) {
        session?.invalidateAndCancel()
        session = nil

        if !redirectedFromHTML, let extracted = Self.extractVideoURLFromHTML(html, baseURL: pageURL) {
            redirectedFromHTML = true
            statusText = "पेज में वीडियो मिल गया — डाउनलोड हो रहा है…"
            asyncTask = Task { @MainActor [weak self] in
                await self?.beginDownload(targetURL: extracted, customReferer: pageURL)
            }
            return
        }

        openInBrowserURL = pageURL
        error = "यह सीधा वीडियो फाइल लिंक नहीं बल्कि एक वेबपेज है। नीचे बटन दबाकर पेज खोलें और वीडियो पर टैप करके डाउनलोड करें।"
    }

    private static func extractVideoURLFromHTML(_ html: String, baseURL: URL) -> URL? {
        let patterns = [
            #"<meta[^>]+property=["']og:video(?::secure_url|:url)?["'][^>]+content=["']([^"']+)["']"#,
            #"<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:video(?::secure_url|:url)?["']"#,
            #"<video[^>]+src=["']([^"']+)["']"#,
            #"<source[^>]+src=["']([^"']+)["']"#,
            #"(https?:\/\/[^\s"'<>\\]+\.(?:mp4|mkv|webm|mov|m4v|avi|ts|flv|wmv|m3u8)(?:\?[^\s"'<>\\]*)?)"#
        ]
        for pat in patterns {
            guard let re = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) else { continue }
            let ns = html as NSString
            let matches = re.matches(in: html, range: NSRange(location: 0, length: ns.length))
            for m in matches where m.numberOfRanges > 1 {
                var raw = ns.substring(with: m.range(at: 1))
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .replacingOccurrences(of: "\\/", with: "/")
                if raw.hasPrefix("//") { raw = "https:" + raw }
                if let candidate = URL(string: raw, relativeTo: baseURL)?.absoluteURL,
                   let scheme = candidate.scheme?.lowercased(), ["http", "https"].contains(scheme) {
                    let ext = candidate.pathExtension.lowercased()
                    if MediaFormat.allPlayableExtensions.contains(ext) || looksLikeHLS(candidate) {
                        return candidate
                    }
                }
            }
        }
        return nil
    }

    // MARK: - HLS (.m3u8) Segment Downloader (Unencrypted + AES-128)

    private func downloadHLS(playlistURL: URL, preloadedText: String? = nil, referer: URL?) async {
        statusText = "HLS स्ट्रीम तैयार हो रही है…"
        let net = await makeConfiguredSession(delegate: nil)
        defer { net.finishTasksAndInvalidate() }

        do {
            var currentURL = playlistURL
            var text: String
            if let preloadedText, !preloadedText.isEmpty {
                text = preloadedText
            } else {
                let (d, resp) = try await net.data(for: buildRequest(for: currentURL, referer: referer))
                if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
                    throw NSError(domain: "HLS", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
                }
                text = String(data: d, encoding: .utf8) ?? ""
            }

            // Master playlist -> pick best 720p/1080p variant
            if text.contains("#EXT-X-STREAM-INF") {
                guard let variant = Self.pickBestHLSVariant(text, baseURL: currentURL) else {
                    throw NSError(domain: "HLS", code: -1, userInfo: [NSLocalizedDescriptionKey: "स्ट्रीम वेरिएंट नहीं मिला।"])
                }
                currentURL = variant
                let (vd, _) = try await net.data(for: buildRequest(for: currentURL, referer: referer))
                text = String(data: vd, encoding: .utf8) ?? ""
            }

            let parsed = try Self.parseHLSMediaPlaylist(text, baseURL: currentURL)
            guard !parsed.segments.isEmpty else {
                throw NSError(domain: "HLS", code: -2, userInfo: [NSLocalizedDescriptionKey: "इस स्ट्रीम में कोई वीडियो सेगमेंट नहीं मिला।"])
            }

            let ext = parsed.initMapURL != nil ? "mp4" : "ts"
            let stem = ((playlistURL.deletingPathExtension().lastPathComponent).isEmpty || playlistURL.deletingPathExtension().lastPathComponent == "master" || playlistURL.deletingPathExtension().lastPathComponent == "index")
                ? "stream-\(Int(Date().timeIntervalSince1970))"
                : playlistURL.deletingPathExtension().lastPathComponent
            let dest = VideoLibrary.folder(for: .downloads).appendingPathComponent("\(stem).\(ext)")
            try? FileManager.default.removeItem(at: dest)
            FileManager.default.createFile(atPath: dest.path, contents: nil)
            let outHandle = try FileHandle(forWritingTo: dest)
            defer { try? outHandle.close() }

            var totalWritten: Int64 = 0
            var keyCache: [URL: Data] = [:]

            if let mapURL = parsed.initMapURL {
                let (mapData, _) = try await net.data(for: buildRequest(for: mapURL, referer: referer))
                try outHandle.write(contentsOf: mapData)
                totalWritten += Int64(mapData.count)
                bytes = totalWritten
            }

            for (idx, seg) in parsed.segments.enumerated() {
                if Task.isCancelled {
                    try? outHandle.close()
                    try? FileManager.default.removeItem(at: dest)
                    return
                }
                statusText = "स्ट्रीम डाउनलोड हो रही है… (\(idx + 1)/\(parsed.segments.count))"
                let (rawSeg, _) = try await net.data(for: buildRequest(for: seg.url, referer: referer))
                let chunk: Data
                if let keyURL = seg.aesKeyURL {
                    let keyData: Data
                    if let cached = keyCache[keyURL] {
                        keyData = cached
                    } else {
                        let (kd, _) = try await net.data(for: buildRequest(for: keyURL, referer: referer))
                        keyCache[keyURL] = kd
                        keyData = kd
                    }
                    let iv = seg.iv ?? Self.defaultHLSIV(sequence: seg.sequence)
                    guard let dec = Self.aes128CBCDecrypt(data: rawSeg, key: keyData, iv: iv) else {
                        throw NSError(domain: "HLS", code: -3, userInfo: [NSLocalizedDescriptionKey: "एन्क्रिप्टेड स्ट्रीम डिक्रिप्ट नहीं हो पाई।"])
                    }
                    chunk = dec
                } else {
                    chunk = rawSeg
                }
                try outHandle.write(contentsOf: chunk)
                totalWritten += Int64(chunk.count)
                bytes = totalWritten
                progress = Double(idx + 1) / Double(parsed.segments.count)
            }

            try outHandle.close()
            done = dest
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }

    private struct HLSSegment {
        let url: URL
        let sequence: UInt64
        let aesKeyURL: URL?
        let iv: Data?
    }

    private static func pickBestHLSVariant(_ master: String, baseURL: URL) -> URL? {
        let lines = master.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var candidates: [(bw: Int, height: Int, url: URL)] = []
        var i = 0
        while i < lines.count {
            let l = lines[i].trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("#EXT-X-STREAM-INF:") {
                let bw = Int(firstMatch(#"BANDWIDTH=(\d+)"#, in: l) ?? "0") ?? 0
                let h = Int(firstMatch(#"RESOLUTION=\d+x(\d+)"#, in: l) ?? "0") ?? 0
                i += 1
                while i < lines.count {
                    let uLine = lines[i].trimmingCharacters(in: .whitespaces)
                    if !uLine.isEmpty && !uLine.hasPrefix("#") {
                        if let resolved = URL(string: uLine, relativeTo: baseURL)?.absoluteURL {
                            candidates.append((bw, h, resolved))
                        }
                        break
                    }
                    i += 1
                }
            }
            i += 1
        }
        // Prefer <= 1080p with highest bandwidth so downloads stay crisp without picking huge 4K streams
        let reasonable = candidates.filter { $0.height == 0 || $0.height <= 1080 }
        let pool = reasonable.isEmpty ? candidates : reasonable
        return pool.max(by: { $0.bw < $1.bw })?.url
    }

    private static func parseHLSMediaPlaylist(_ text: String, baseURL: URL) throws -> (initMapURL: URL?, segments: [HLSSegment]) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var initMap: URL?
        var seq: UInt64 = 0
        var currentKeyURL: URL?
        var currentIV: Data?
        var segments: [HLSSegment] = []

        for raw in lines {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty { continue }
            if l.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                seq = UInt64(l.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count).trimmingCharacters(in: .whitespaces)) ?? 0
            } else if l.hasPrefix("#EXT-X-MAP:") {
                if let uri = firstMatch(#"URI="([^"]+)""#, in: l),
                   let u = URL(string: uri, relativeTo: baseURL)?.absoluteURL {
                    initMap = u
                }
            } else if l.hasPrefix("#EXT-X-KEY:") {
                let method = (firstMatch(#"METHOD=([A-Z0-9-]+)"#, in: l) ?? "NONE").uppercased()
                if method == "NONE" {
                    currentKeyURL = nil
                    currentIV = nil
                } else if method == "AES-128" {
                    if let uri = firstMatch(#"URI="([^"]+)""#, in: l) {
                        currentKeyURL = URL(string: uri, relativeTo: baseURL)?.absoluteURL
                    }
                    if let ivHex = firstMatch(#"IV=0[xX]([0-9a-fA-F]+)"#, in: l) {
                        currentIV = hexToData(ivHex)
                    } else {
                        currentIV = nil
                    }
                } else {
                    throw NSError(domain: "HLS", code: -10, userInfo: [
                        NSLocalizedDescriptionKey: "यह वीडियो DRM (\(method)) से लॉक है, इसलिए सीधे डाउनलोड नहीं हो सकता — कृपया 'लाइव डब' इस्तेमाल करें।"
                    ])
                }
            } else if !l.hasPrefix("#") {
                if let segURL = URL(string: l, relativeTo: baseURL)?.absoluteURL {
                    segments.append(HLSSegment(url: segURL, sequence: seq, aesKeyURL: currentKeyURL, iv: currentIV))
                    seq += 1
                }
            }
        }
        return (initMap, segments)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    private static func defaultHLSIV(sequence: UInt64) -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        var s = sequence.bigEndian
        withUnsafeBytes(of: &s) { ptr in
            for i in 0..<8 { bytes[8 + i] = ptr[i] }
        }
        return Data(bytes)
    }

    private static func hexToData(_ hex: String) -> Data? {
        let padded = hex.count < 32 ? String(repeating: "0", count: 32 - hex.count) + hex : String(hex.suffix(32))
        var out = Data(capacity: 16)
        var idx = padded.startIndex
        while idx < padded.endIndex {
            let next = padded.index(idx, offsetBy: 2, limitedBy: padded.endIndex) ?? padded.endIndex
            guard let b = UInt8(padded[idx..<next], radix: 16) else { return nil }
            out.append(b)
            idx = next
        }
        return out.count == 16 ? out : nil
    }

    private static func aes128CBCDecrypt(data: Data, key: Data, iv: Data) -> Data? {
        guard key.count == kCCKeySizeAES128, iv.count == kCCBlockSizeAES128 else { return nil }
        let outCap = data.count + kCCBlockSizeAES128
        var out = Data(count: outCap)
        var moved: size_t = 0
        let status = out.withUnsafeMutableBytes { outPtr in
            data.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    iv.withUnsafeBytes { ivPtr in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, key.count,
                            ivPtr.baseAddress,
                            inPtr.baseAddress, data.count,
                            outPtr.baseAddress, outCap,
                            &moved
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        out.count = moved
        return out
    }

    // MARK: - File Naming Helpers

    nonisolated static func extensionForMime(_ mime: String) -> String? {
        let m = mime.lowercased()
        if m.contains("matroska") || m.hasSuffix("/mkv") { return "mkv" }
        if m.contains("webm") { return "webm" }
        if m.contains("msvideo") || m.contains("avi") { return "avi" }
        if m.contains("mp2t") { return "ts" }
        if m.contains("x-flv") || m.contains("flv") { return "flv" }
        if m.contains("ms-wmv") || m.contains("ms-asf") { return "wmv" }
        if m.contains("quicktime") { return "mov" }
        if m.contains("ogg") { return "ogv" }
        if m.contains("mpeg") && m.contains("audio") { return "mp3" }
        if m.contains("mp4") { return "mp4" }
        return nil
    }

    nonisolated static func fileName(for suggested: String?, url: URL?, mimeType: String?) -> String {
        let urlExt = url?.pathExtension.lowercased() ?? ""
        let sugExt = ((suggested ?? "") as NSString).pathExtension.lowercased()
        let mimeExt = mimeType.flatMap { extensionForMime($0) }

        let chosenExt: String
        if MediaFormat.allPlayableExtensions.contains(urlExt) {
            chosenExt = urlExt
        } else if MediaFormat.allPlayableExtensions.contains(sugExt) {
            chosenExt = sugExt
        } else if let mimeExt {
            chosenExt = mimeExt
        } else {
            chosenExt = "mp4"
        }

        var stem = ""
        if let s = suggested, !s.isEmpty {
            let candidate = (s as NSString).deletingPathExtension
            if candidate.lowercased() != "download" && candidate.lowercased() != "stream" && candidate.lowercased() != "video" {
                stem = candidate
            }
        }
        if stem.isEmpty, let u = url {
            let candidate = u.deletingPathExtension().lastPathComponent
            if !candidate.isEmpty && candidate != "/" {
                stem = candidate
            }
        }
        if stem.isEmpty { stem = "video-\(Int(Date().timeIntervalSince1970))" }
        let safeStem = stem
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return "\(safeStem).\(chosenExt)"
    }
}

struct DownloadView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var dl: Downloader

    init(url: URL) { _dl = StateObject(wrappedValue: Downloader(url: url)) }

    var body: some View {
        if let yt = LinkRouter.youtubeID(dl.url) {
            YouTubeDownloadSheet(videoId: yt, embedded: true)
                .environmentObject(state)
                .navigationTitle("YouTube डाउनलोड")
                .navigationBarTitleDisplayMode(.inline)
        } else {
            standardDownloadBody
        }
    }

    private var standardDownloadBody: some View {
        VStack(spacing: 18) {
            Image(systemName: dl.error == nil ? "arrow.down.circle" : "exclamationmark.triangle.fill")
                .font(.system(size: 54))
                .foregroundStyle(dl.error == nil ? Theme.accent : Theme.gold)
            Text(dl.error == nil ? dl.statusText : "डाउनलोड रुका")
                .font(.headline)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            Text(dl.url.host ?? "").font(.caption).foregroundStyle(.secondary)

            if dl.error == nil {
                if dl.progress > 0 {
                    ProgressView(value: min(1, dl.progress))
                        .tint(Theme.accent)
                        .padding(.horizontal, 40)
                } else {
                    ProgressView().tint(Theme.accent)
                }
                Text(ByteCountFormatter.string(fromByteCount: dl.bytes, countStyle: .file))
                    .font(.caption.monospacedDigit())
            }

            if let e = dl.error {
                Text(e)
                    .font(.footnote)
                    .foregroundStyle(Theme.gold)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                if let pageURL = dl.openInBrowserURL {
                    Button {
                        if !state.path.isEmpty { state.path.removeLast() }
                        state.path.append(.web(pageURL))
                    } label: {
                        Label("पेज ब्राउज़र में खोलकर वीडियो चुनें", systemImage: "safari")
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                }

                if let yt = LinkRouter.youtubeID(dl.url) {
                    Button {
                        if !state.path.isEmpty { state.path.removeLast() }
                        state.path.append(.youtube(yt))
                    } label: {
                        Label("YouTube डब प्लेयर में खोलें", systemImage: "play.rectangle.fill")
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.deep.ignoresSafeArea())
        .foregroundStyle(.white)
        .navigationTitle("डाउनलोड")
        .onAppear { dl.start() }
        .onDisappear { if dl.done == nil { dl.cancel() } }
        .onChange(of: dl.done) { _, u in
            if let u {
                state.libraryVersion += 1
                state.selectedTab = .videos
                if !state.path.isEmpty { state.path.removeLast() }
                state.path.append(.local(u))
            }
        }
    }
}
