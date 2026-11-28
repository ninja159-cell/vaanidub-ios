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

    /// Live-dub messages (tick / cue / capmode / pcm / panel) are handed to the live session.
    var onLive: (([String: Any]) -> Void)?
    weak var webView: WKWebView?
    let start: URL
    private var frames: [String: FrameState] = [:]

    init(start: URL) {
        self.start = start
        self.currentPageURL = start
    }

    func js(_ code: String) { webView?.evaluateJavaScript(code) }

    func makeWebView() -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let ucc = WKUserContentController()
        // Inject at document start across all frames so fetch/XHR subtitle & stream hooks catch initial requests.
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
            let dest = VideoLibrary.folder.appendingPathComponent("\(baseName)-\(Int(Date().timeIntervalSince1970)).\(ext)")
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

    func tryBlobDownload() {
        extractingBlob = true
        pickWarning = nil
        webView?.evaluateJavaScript("window.__vdExtractBlob && __vdExtractBlob()")
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self, self.extractingBlob else { return }
            self.extractingBlob = false
            self.pickWarning = "यह वीडियो स्ट्रीम सीधे डाउनलोड नहीं हो सकती — कृपया ऊपर 'लाइव डब' इस्तेमाल करें।"
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if let u = webView.url {
            currentPageURL = u
        }
        frames.removeAll()
        recomputeMergedState()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let u = webView.url { currentPageURL = u }
        if let t = webView.title, !t.isEmpty { title = t }
        rescan()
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

/// Live dub for a video on any website: dubs straight from the page's subtitles (HTML5 textTracks,
/// intercepted .vtt/.srt files, or live DOM caption overlays) in real time using Apple Translation + Vaani/iOS voices.
@MainActor
final class WebLiveDubSession: ObservableObject, DubPlayback {
    @Published var active = false
    @Published var status = ""
    @Published var warning: String?
    @Published var captions = false
    @Published var captionsVisible = true
    @Published var userSpeed: Float = 1.0

    let engine = DubEngine()
    let translator = TranslatorBridge()
    private let finder: WebFinder
    private weak var appState: AppState?
    private var target: DubLanguage = .hi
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

    private var cueContinuation: AsyncStream<[String: Any]>.Continuation?
    private var cueWorker: Task<Void, Never>?
    private var lineSub: AnyCancellable?

    init(finder: WebFinder) {
        self.finder = finder
        engine.playback = self
        finder.onLive = { [weak self] m in self?.handle(m) }
        lineSub = engine.$current.sink { [weak self] cur in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.active, cur != nil {
                    self.status = "डब बोल रहा है · \(self.target.hindiName)"
                } else if self.active, self.captions {
                    self.status = "सुन रहा हूँ… (\(self.target.hindiName) डब चालू)"
                }
                self.syncPanel(lineText: cur?.text ?? "")
            }
        }
        startCueWorker()
    }

    private func startCueWorker() {
        cueWorker?.cancel()
        cueContinuation?.finish()
        let (stream, cont) = AsyncStream<[String: Any]>.makeStream()
        cueContinuation = cont
        cueWorker = Task { @MainActor [weak self] in
            for await m in stream {
                guard let self, !Task.isCancelled else { break }
                if self.active {
                    await self.processCueSerial(m)
                }
            }
        }
    }

    func configure(state: AppState) {
        self.appState = state
        target = state.target
        if state.target == .hi { VoiceLibrary.warmUp(state.voiceIDs["hi"]) }
        hinglish = state.hinglish
        muteWhileSpeaking = state.ytMuteWhileSpeaking
        engine.language = target
        engine.voiceMode = state.voiceMode
        engine.originalLevel = Float(state.origVolume)
        engine.autoSlow = state.autoSlow
        engine.preferredVoiceID = state.voiceIDs[target.rawValue].flatMap { $0.isEmpty ? nil : $0 }
        try? AVAudioSessionHelper.activate()
        syncPanel()
    }

    func start() {
        guard !active else { return }
        try? AVAudioSessionHelper.activate()
        if target == .hi { VoiceLibrary.warmUp(appState?.voiceIDs["hi"]) }
        active = true
        warning = nil
        seenCueKeys.removeAll()
        status = captions
            ? "सुन रहा हूँ… (\(target.hindiName) डब चालू)"
            : "वीडियो चलाइए और सबटाइटल (CC) चालू रखें — सुन रहा हूँ…"
        finder.js("window.__vdCap && __vdCap.start()")
        syncPanel()
    }

    func stop() {
        active = false
        prepared = false
        seenCueKeys.removeAll()
        finder.js("window.__vdCap && (__vdCap.stop(), __vdCap.setGain(1))")
        engine.stop()
        status = ""
        syncPanel(lineText: "")
    }

    func toggle() { active ? stop() : start() }

    func switchLanguage(_ newLang: DubLanguage) {
        guard newLang != target else { return }
        appState?.target = newLang
        target = newLang
        if newLang == .hi { VoiceLibrary.warmUp(appState?.voiceIDs["hi"]) }
        engine.stop()
        engine.setLines([])
        engine.language = newLang
        engine.preferredVoiceID = appState?.voiceIDs[newLang.rawValue].flatMap { $0.isEmpty ? nil : $0 }
        prepared = false
        canTranslate = false
        seenCueKeys.removeAll()
        if active {
            status = "भाषा बदली (\(newLang.hindiName)) — सुन रहा हूँ…"
            finder.js("window.__vdCap && __vdCap.start()")
        }
        syncPanel(lineText: "")
    }

    func setCaptionsVisible(_ on: Bool) {
        captionsVisible = on
        finder.js("window.__vdCap && __vdCap.setCaptions(\(on ? "true" : "false"))")
        syncPanel()
    }

    func setUserSpeed(_ speed: Float) {
        userSpeed = speed
        finder.js("window.__vdCap && __vdCap.setUserSpeed(\(speed))")
        syncPanel()
    }

    func close() {
        stop()
        cueWorker?.cancel()
        cueContinuation?.finish()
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

    // MARK: - Incoming JS Messages

    private func handle(_ m: [String: Any]) {
        switch m["type"] as? String {
        case "tick":
            let t = (m["t"] as? NSNumber)?.doubleValue ?? 0
            let playing = (m["playing"] as? Bool) ?? false
            let hasCap = (m["hasCaptions"] as? Bool) ?? false
            let src = m["src"] as? String ?? ""
            if !src.isEmpty && !lastSrc.isEmpty && src != lastSrc {
                engine.setLines([])
                prepared = false
                seenCueKeys.removeAll()
            }
            if !src.isEmpty { lastSrc = src }
            lastTickTime = t
            isVideoPlaying = playing
            if hasCap && !captions {
                captions = true
                if active && engine.current == nil {
                    status = "सबटाइटल मिल गए — \(target.hindiName) डब चालू"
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
            if active {
                status = "सबटाइटल मिल गए — \(target.hindiName) डब हो रहा है…"
                syncPanel()
            }

        case "cue":
            captions = true
            if active {
                cueContinuation?.yield(m)
            }

        case "capfail":
            if !captions {
                warning = "इस वीडियो की आवाज़ सीधे नहीं पकड़ी जा सकी — वीडियो में सबटाइटल (CC) चालू करें या डाउनलोड करके डब करें।"
            }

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

    private func processCueSerial(_ m: [String: Any]) async {
        guard active else { return }
        guard let text = (m["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        let rawStart = (m["start"] as? NSNumber)?.doubleValue ?? lastTickTime
        let rawEnd = (m["end"] as? NSNumber)?.doubleValue ?? (rawStart + 3.0)

        let dedupeKey = "\(Int((rawStart * 2).rounded()))|\(text)"
        let nowDate = Date()
        seenCueKeys = seenCueKeys.filter { nowDate.timeIntervalSince($0.value) < 25 }
        if seenCueKeys[dedupeKey] != nil { return }
        seenCueKeys[dedupeKey] = nowDate

        let rawLang = (m["lang"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? capLang
        let normalizedSrc = LangUtil.base(rawLang)
        let effectiveSrc = normalizedSrc.isEmpty ? LangUtil.infer(fromText: text) : normalizedSrc

        if !prepared {
            status = "अनुवाद तैयार हो रहा है…"
            syncPanel()
            if LangUtil.same(effectiveSrc, target.rawValue) {
                canTranslate = false
            } else {
                let srcLocale = LangUtil.appleLanguage(fromWhisper: effectiveSrc, sampleText: text)
                canTranslate = await translator.prepare(source: srcLocale, target: target.localeLanguage)
                if !canTranslate {
                    warning = "इस भाषा का सीधा अनुवाद उपलब्ध नहीं है — मूल सबटाइटल पढ़ रहा हूँ।"
                }
            }
            prepared = true
            status = "सबटाइटल से \(target.hindiName) डब चल रहा है"
            syncPanel()
        }

        guard active else { return }

        var out = text
        if canTranslate {
            do {
                if let translated = try await translator.translate([text]).first, !translated.isEmpty {
                    out = translated
                }
            } catch {
                warning = "अनुवाद में देरी (\(error.localizedDescription)) — मूल लाइन बोल रहा हूँ।"
            }
        }
        if target == .hi && hinglish {
            out = Hinglish.shared.convert(out, english: LangUtil.same(effectiveSrc, "en") ? text : nil)
        }

        // Align cue timing with current video clock so live cues still speak even after initial translation latency.
        let now = lastTickTime
        let alignedStart = rawStart < now - 1.5 ? max(rawStart, now - 0.15) : rawStart
        let minDuration = max(1.8, Double(out.count) / max(8.0, target.charsPerSecond))
        let alignedEnd = max(rawEnd, alignedStart + minDuration)

        let line = DubLine(id: nextID, start: alignedStart, end: alignedEnd, source: text, text: out, pitch: nil)
        nextID += 1
        engine.append([line])

        // Immediately tick if the video is playing so speech starts without waiting for the next 150ms web tick.
        if active {
            engine.tick(time: max(lastTickTime, alignedStart), playing: isVideoPlaying || lastTickTime > 0)
        }
    }
}

// MARK: - Web Browser + Live Dub + Video Picker & Downloader View

struct WebBrowserView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var finder: WebFinder
    @StateObject private var live: WebLiveDubSession
    @State private var showLinkField = false
    @State private var manualDownloadLink = ""
    @State private var isFullScreen = false
    @State private var fsShowControls = true
    @State private var orbPanelOpen = false
    @State private var fsHideTask: Task<Void, Never>?

    init(url: URL) {
        let f = WebFinder(start: url)
        _finder = StateObject(wrappedValue: f)
        _live = StateObject(wrappedValue: WebLiveDubSession(finder: f))
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                WebViewHost { finder.makeWebView() }
                    .ignoresSafeArea(edges: isFullScreen ? .all : [])

                // Visible live dub status pill right on the player edge when live dub is active
                if live.active && !isFullScreen {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(live.engine.current != nil ? Theme.accent : Theme.gold)
                            .frame(width: 8, height: 8)
                        Text(live.engine.current != nil
                             ? "डब बोल रहा है · \(state.target.hindiName)"
                             : (live.status.isEmpty ? "सुन रहा हूँ…" : live.status))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.deep.opacity(0.86), in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.5), lineWidth: 1))
                    .padding(10)
                    .allowsHitTesting(false)
                }

                if isFullScreen {
                    webFullScreenOverlay
                }
            }

            if !isFullScreen {
                if live.active {
                    DubStrip(engine: live.engine, status: live.status, warning: live.warning ?? finder.pickWarning)
                } else if let warn = finder.pickWarning ?? live.warning {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill").foregroundStyle(Theme.gold)
                        Text(warn).font(.caption).foregroundStyle(Theme.gold)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Theme.deep)
                }

                bottomControls
            }
        }
        .translationHost(live.translator)
        .navigationTitle(finder.title.isEmpty ? (finder.currentPageURL.host ?? "वेब") : finder.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isFullScreen ? .hidden : .visible, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                LanguageMenu {
                    live.switchLanguage(state.target)
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isFullScreen = true
                        fsShowControls = true
                    }
                    scheduleHideWebFS()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityLabel("Fullscreen")
            }
        }
        .keepScreenAwake()
        .onAppear { live.configure(state: state) }
        .onDisappear { live.close() }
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

    private var bottomControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 1. Live subtitle dub toggle
            HStack(spacing: 8) {
                if live.active {
                    Button { live.stop() } label: {
                        Label("लाइव डब बंद करें", systemImage: "stop.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.gold)
                } else {
                    Button { live.start() } label: {
                        Label(
                            live.captions
                                ? "लाइव \(state.target.hindiName) डब चालू करें (सबटाइटल तैयार)"
                                : "लाइव \(state.target.hindiName) डब (सबटाइटल से)",
                            systemImage: "captions.bubble.fill"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                }
            }

            // 2. Tap-to-pick + Download chosen video row
            HStack(spacing: 8) {
                Button {
                    finder.pickVideo()
                } label: {
                    Label(finder.picked ? "वीडियो चुना ✓ (बदलें)" : "वीडियो चुनें (टैप)", systemImage: "hand.tap.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(finder.picked ? Theme.accent : Theme.gold)

                Button {
                    triggerDownloadChosenVideo()
                } label: {
                    if finder.extractingBlob {
                        HStack(spacing: 6) {
                            ProgressView().tint(.white)
                            Text("सेव हो रहा है…")
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        Label(
                            finder.picked ? "चुनी हुई डाउनलोड करें" : "डाउनलोड और डब",
                            systemImage: "arrow.down.circle.fill"
                        )
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(finder.videos.isEmpty && !finder.hasBlobUrl ? .gray : Theme.accent)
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
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }

            // 3. Expandable paste-a-link direct download box
            DisclosureGroup(isExpanded: $showLinkField) {
                HStack(spacing: 8) {
                    TextField("सीधा वीडियो लिंक (MP4, MKV, M3U8 या पेज URL)", text: $manualDownloadLink)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.footnote)
                        .padding(8)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
                    Button {
                        if let clip = UIPasteboard.general.string { manualDownloadLink = clip }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .padding(8)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
                    }
                    Button("Download") {
                        startManualLinkDownload()
                    }
                    .buttonStyle(.borderedProminent)
                    .font(.footnote.weight(.bold))
                    .disabled(manualDownloadLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.top, 6)
            } label: {
                Label("लिंक पेस्ट करके डाउनलोड करें", systemImage: "link.badge.plus")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
            }

            Text(live.active
                 ? (live.captions ? "सबटाइटल से तुरंत \(state.target.hindiName) आवाज़ आ रही है।" : "वीडियो में CC/Subtitles चालू करें, या “डाउनलोड और डब” से पूरा वीडियो फोन पर डब करें।")
                 : "सबटाइटल वाले वीडियो के लिए “लाइव डब” दबाएँ, या वीडियो पर टैप करके डाउनलोड और डब करें।")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.68))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.deep)
    }

    private var webFullScreenOverlay: some View {
        ZStack {
            // Top-left exit fullscreen pill (auto-hides with controls)
            if fsShowControls {
                VStack {
                    HStack {
                        Button {
                            orbPanelOpen = false
                            withAnimation(.easeInOut(duration: 0.2)) { isFullScreen = false }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.down.right.and.arrow.up.left")
                                Text("वापस")
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.black.opacity(0.68), in: Capsule())
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    Spacer()
                }
            }

            // Wake button strip along top edge when controls are hidden so WKWebView stays interactive
            if !fsShowControls && !orbPanelOpen {
                VStack {
                    Color.clear
                        .frame(height: 36)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.18)) { fsShowControls = true }
                            scheduleHideWebFS()
                        }
                    Spacer()
                }
            }

            // Fullscreen dubbed caption banner
            if live.active, live.captionsVisible, let line = live.engine.current {
                VStack {
                    Spacer()
                    Text(line.text)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
                        .padding(.bottom, 28)
                }
                .allowsHitTesting(false)
            }

            // Floating Assistant Orb + Slide-Out Panel (always reachable in web fullscreen; wakes on tap)
            FullscreenAssistantOrb(
                controlsVisible: true,
                panelOpen: $orbPanelOpen,
                dubEnabled: live.active,
                onToggleDub: { wantOn in
                    if wantOn != live.active { live.toggle() }
                },
                dubLanguage: state.target,
                onSelectLanguage: { newLang in
                    live.switchLanguage(newLang)
                },
                captionsEnabled: live.captionsVisible,
                onToggleCaptions: { live.setCaptionsVisible($0) },
                playbackSpeed: live.userSpeed,
                onSelectSpeed: { live.setUserSpeed($0) },
                statusText: !live.status.isEmpty ? live.status : (live.active ? "सुन रहा हूँ…" : "डब बंद"),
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
            withAnimation(.easeInOut(duration: 0.2)) { fsShowControls = false }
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

    private func startManualLinkDownload() {
        guard let url = LinkRouter.normalize(manualDownloadLink) else {
            finder.pickWarning = "कृपया सही लिंक डालें (https://…)"
            return
        }
        if let yt = LinkRouter.youtubeID(url) {
            state.path.append(.youtube(yt))
            return
        }
        Downloader.setReferer(finder.currentPageURL, for: url)
        manualDownloadLink = ""
        state.path.append(.download(url))
    }
}

// MARK: - Video Downloader (Direct Files + HLS .m3u8 + Webpage Video Discovery + Cookie Sync)

@MainActor
final class Downloader: NSObject, ObservableObject, URLSessionDownloadDelegate {
    private static var referers: [String: URL] = [:]

    static func setReferer(_ referer: URL?, for target: URL) {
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
        var dest = VideoLibrary.folder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dest.path) {
            let stem = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            dest = VideoLibrary.folder.appendingPathComponent("\(stem)-\(Int(Date().timeIntervalSince1970)).\(ext)")
        }
        let result: Result<URL, Error>
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            result = .success(dest)
        } catch {
            result = .failure(error)
        }
        MainActor.assumeIsolated {
            switch result {
            case .success(let u): done = u
            case .failure(let e): error = e.localizedDescription
            }
        }
    }

    nonisolated func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        guard let e else { return }
        MainActor.assumeIsolated {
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
            let dest = VideoLibrary.folder.appendingPathComponent("\(stem).\(ext)")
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
