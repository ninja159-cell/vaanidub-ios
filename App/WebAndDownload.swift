import SwiftUI
import WebKit

/// Any other website: browse it, and when a page has a real video file, download and dub it.
@MainActor
final class WebFinder: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate {
    @Published var videos: [URL] = []
    @Published var onlyStreams = false
    @Published var picked = false
    @Published var count = 0
    @Published var title = ""
    @Published var youtubeID: String?
    /// Live-dub messages (tick / cue / capmode / pcm / panel) are handed to the live session.
    var onLive: (([String: Any]) -> Void)?
    weak var webView: WKWebView?
    let start: URL

    init(start: URL) { self.start = start }

    func js(_ code: String) { webView?.evaluateJavaScript(code) }

    func makeWebView() -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: ScriptLoader.js("web-find"), injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(source: ScriptLoader.js("web-capture"), injectionTime: .atDocumentEnd, forMainFrameOnly: false))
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
        guard let m = message.body as? [String: Any] else { return }
        guard (m["type"] as? String) == "videos" else { onLive?(m); return }
        let urls = (m["urls"] as? [String] ?? []).compactMap(URL.init(string:))
        videos = urls
        onlyStreams = urls.isEmpty && ((m["blob"] as? Bool) ?? false)
        picked = (m["picked"] as? Bool) ?? false
        count = (m["count"] as? Int) ?? 0
        if let t = m["title"] as? String { title = t }
    }

    /// Let the person tap the exact video they want (instead of the app guessing).
    func pickVideo() { webView?.evaluateJavaScript("window.__vdPick && __vdPick()") }
    func clearPick() { webView?.evaluateJavaScript("window.__vdClearPick && __vdClearPick()") }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if let url = navigationAction.request.url, let id = LinkRouter.youtubeID(url), navigationAction.targetFrame?.isMainFrame ?? true {
            youtubeID = id
            return .cancel
        }
        return .allow
    }
}

/// Live dub for a video on any website: dubs straight from the page's own subtitles the instant they
/// appear (no download, no listening). Reuses the dub engine and Apple translation.
@MainActor
final class WebLiveDubSession: ObservableObject, DubPlayback {
    @Published var active = false
    @Published var status = ""
    @Published var warning: String?
    @Published var captions = false

    let engine = DubEngine()
    let translator = TranslatorBridge()
    private let finder: WebFinder
    private var target: DubLanguage = .hi
    private var hinglish = true
    private var muteWhileSpeaking = true
    private var nextID = 0
    private var capLang = ""
    private var prepared = false
    private var canTranslate = false
    private var lastSrc = ""

    init(finder: WebFinder) {
        self.finder = finder
        engine.playback = self
        finder.onLive = { [weak self] m in self?.handle(m) }
    }

    func configure(state: AppState) {
        target = state.target
        hinglish = state.hinglish
        muteWhileSpeaking = state.ytMuteWhileSpeaking
        engine.language = target
        engine.voiceMode = state.voiceMode
        engine.originalLevel = Float(state.origVolume)
        engine.autoSlow = state.autoSlow
        engine.preferredVoiceID = state.voiceIDs[target.rawValue]
    }

    func start() {
        guard !active else { return }
        active = true
        status = "वीडियो चलाइए…"
        finder.js("window.__vdCap && __vdCap.start()")
        syncPanel()
    }

    func stop() {
        active = false
        prepared = false; capLang = ""; captions = false
        finder.js("window.__vdCap && (__vdCap.stop(), __vdCap.setGain(1))")
        engine.stop()
        status = ""
        syncPanel()
    }

    func toggle() { active ? stop() : start() }

    private func syncPanel() { finder.js("window.__vdPanelSet && __vdPanelSet({on:\(active)})") }

    // MARK: DubPlayback
    func setOriginalLevel(_ level: Float) { if muteWhileSpeaking { finder.js("window.__vdCap && __vdCap.setGain(\(level))") } }
    func setRate(_ rate: Float) { finder.js("window.__vdCap && __vdCap.setRate(\(rate))") }

    private func handle(_ m: [String: Any]) {
        switch m["type"] as? String {
        case "tick":
            let t = (m["t"] as? NSNumber)?.doubleValue ?? 0
            let src = m["src"] as? String ?? ""
            if (!lastSrc.isEmpty && src != lastSrc) { engine.setLines([]); prepared = false }
            lastSrc = src
            if active { engine.tick(time: t, playing: (m["playing"] as? Bool) ?? false) }
        case "capmode":
            capLang = m["lang"] as? String ?? ""
            captions = true
            if active { status = "सबटाइटल से डब हो रहा है…" }
        case "cue":
            if active { Task { await speakCue(m) } }
        case "capfail":
            warning = "इस वीडियो की आवाज़ नहीं पकड़ पाया।"
        case "panel":
            switch m["action"] as? String {
            case "toggle": toggle()
            case "pick": finder.pickVideo()
            default: break
            }
        default:
            break
        }
    }

    private func speakCue(_ m: [String: Any]) async {
        guard let text = (m["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        let start = (m["start"] as? NSNumber)?.doubleValue ?? 0
        let end = (m["end"] as? NSNumber)?.doubleValue ?? (start + 3)
        let src = (m["lang"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (capLang.isEmpty ? "en" : capLang)
        if !prepared {
            prepared = true
            if LangUtil.same(src, target.rawValue) {
                canTranslate = false
            } else {
                canTranslate = await translator.prepare(source: LangUtil.appleLanguage(fromWhisper: src), target: target.localeLanguage)
            }
            status = "सबटाइटल से \(target.hindiName) डब चल रहा है"
        }
        var out = text
        if canTranslate { out = (try? await translator.translate([text]))?.first ?? text }
        if target == .hi && hinglish { out = Hinglish.shared.convert(out, english: LangUtil.same(src, "en") ? text : nil) }
        engine.append([DubLine(id: nextID, start: start, end: end, source: text, text: out, pitch: nil)])
        nextID += 1
    }
}

struct WebBrowserView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var finder: WebFinder
    @StateObject private var live: WebLiveDubSession

    init(url: URL) {
        let f = WebFinder(start: url)
        _finder = StateObject(wrappedValue: f)
        _live = StateObject(wrappedValue: WebLiveDubSession(finder: f))
    }

    var body: some View {
        VStack(spacing: 0) {
            WebViewHost { finder.makeWebView() }
            if live.active { DubStrip(engine: live.engine, status: live.status, warning: live.warning) }
            VStack(alignment: .leading, spacing: 8) {
                // Live dub: reads the video's subtitles and speaks them as they appear — no download.
                if live.active {
                    Button { live.stop() } label: {
                        Label("लाइव डब बंद करें", systemImage: "stop.circle").frame(maxWidth: .infinity)
                    }.buttonStyle(.bordered).tint(Theme.gold)
                } else {
                    Button { live.start() } label: {
                        Label("लाइव \(state.target.hindiName) डब (सबटाइटल से)", systemImage: "captions.bubble").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).tint(Theme.accent)
                }
                // Full download, when the site exposes a direct file.
                if let first = finder.videos.first {
                    Button { state.path.append(.download(first)) } label: {
                        Label(finder.picked ? "चुनी हुई वीडियो डाउनलोड करके डब करें" : "पूरा वीडियो डाउनलोड करके डब करें", systemImage: "arrow.down.circle")
                            .frame(maxWidth: .infinity)
                    }.buttonStyle(.bordered)
                }
                Text(live.active ? (live.captions ? "वीडियो की सबटाइटल से डब हो रहा है।" : "अगर इस वीडियो में सबटाइटल नहीं हैं, तो डाउनलोड करके डब करें।")
                     : "वीडियो चलाइए और “लाइव डब” दबाइए — सबटाइटल से तुरंत \(state.target.hindiName) आवाज़ आएगी।")
                    .font(.footnote).foregroundStyle(.white.opacity(0.7))
                // Point at the exact video when ads or several videos confuse the app.
                if finder.count > 1 || finder.onlyStreams {
                    HStack(spacing: 10) {
                        Button { finder.pickVideo() } label: {
                            Label(finder.picked ? "दूसरी वीडियो चुनें" : "वीडियो खुद चुनें (टैप करें)", systemImage: "hand.tap")
                        }
                        .buttonStyle(.bordered).tint(Theme.gold)
                        if finder.picked {
                            Button("अपने-आप चुनें") { finder.clearPick() }.buttonStyle(.bordered)
                        }
                    }
                    .font(.footnote)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.deep)
        }
        .translationHost(live.translator)
        .navigationTitle(finder.title.isEmpty ? (finder.start.host ?? "वेब") : finder.title)
        .navigationBarTitleDisplayMode(.inline)
        .keepScreenAwake()
        .onAppear { live.configure(state: state) }
        .onChange(of: finder.youtubeID) { _, id in
            if let id { state.path.append(.youtube(id)); finder.youtubeID = nil }
        }
    }
}

/// Downloads a direct video link into the app's folder, then opens it for dubbing.
@MainActor
final class Downloader: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published var progress: Double = 0
    @Published var bytes: Int64 = 0
    @Published var error: String?
    @Published var done: URL?
    private var session: URLSession?
    let url: URL

    init(url: URL) { self.url = url }

    func start() {
        guard session == nil else { return }
        let s = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        session = s
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        s.downloadTask(with: req).resume()
    }

    func cancel() { session?.invalidateAndCancel() }

    nonisolated func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite t: Int64) {
        MainActor.assumeIsolated {
            bytes = w
            progress = t > 0 ? Double(w) / Double(t) : 0
        }
    }

    nonisolated func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // the temp file disappears after this call returns: move it now
        let name = Downloader.fileName(for: downloadTask.response?.suggestedFilename, url: downloadTask.originalRequest?.url)
        var dest = VideoLibrary.folder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dest.path) {
            dest = VideoLibrary.folder.appendingPathComponent("\(Int(Date().timeIntervalSince1970))-\(name)")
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
            if (e as NSError).code != NSURLErrorCancelled { error = e.localizedDescription }
        }
    }

    nonisolated static func fileName(for suggested: String?, url: URL?) -> String {
        var n = suggested ?? url?.lastPathComponent ?? "video.mp4"
        if n.isEmpty || n == "/" { n = "video.mp4" }
        if !n.contains(".") { n += ".mp4" }
        return n.replacingOccurrences(of: "/", with: "_")
    }
}

struct DownloadView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var dl: Downloader

    init(url: URL) { _dl = StateObject(wrappedValue: Downloader(url: url)) }

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "arrow.down.circle").font(.system(size: 54)).foregroundStyle(Theme.accent)
            Text("वीडियो डाउनलोड हो रहा है…").font(.headline)
            Text(dl.url.host ?? "").font(.caption).foregroundStyle(.secondary)
            if dl.progress > 0 {
                ProgressView(value: dl.progress).tint(Theme.accent).padding(.horizontal, 40)
            } else {
                ProgressView().tint(Theme.accent)
            }
            Text(ByteCountFormatter.string(fromByteCount: dl.bytes, countStyle: .file)).font(.caption.monospacedDigit())
            if let e = dl.error {
                Text("डाउनलोड नहीं हुआ: \(e)").font(.footnote).foregroundStyle(Theme.gold).multilineTextAlignment(.center).padding()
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
                if !state.path.isEmpty { state.path.removeLast() }
                state.path.append(.local(u))
            }
        }
    }
}
