import AVFoundation
import SwiftUI
import WebKit

enum ScriptLoader {
    static func js(_ name: String) -> String {
        let url = Bundle.main.url(forResource: name, withExtension: "js", subdirectory: "Resources/js")
            ?? Bundle.main.url(forResource: name, withExtension: "js", subdirectory: "js")
            ?? Bundle.main.url(forResource: name, withExtension: "js")
        return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    /// The shared desktop modules wrapped as `__vdMods.<name>`, then the page script.
    static func youtubePageScript() -> String {
        var s = "var __vdMods = window.__vdMods || {}; window.__vdMods = __vdMods;\n"
        for m in ["tracks", "captions"] {
            s += "__vdMods['\(m)'] = (function(){ var module = { exports: {} }; var exports = module.exports;\n"
            s += js(m)
            s += "\n; return module.exports; })();\n"
        }
        return s + js("yt-page")
    }
}

/// Avoids WKUserContentController keeping the coordinator alive forever.
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(c, didReceive: m)
    }
}

/// Dubbing a YouTube video playing on m.youtube.com inside the app.
@MainActor
final class YouTubeDubSession: NSObject, ObservableObject, DubPlayback, WKScriptMessageHandler, WKNavigationDelegate {
    let engine = DubEngine()
    let translator = TranslatorBridge()
    @Published var status = "YouTube खुल रहा है…"
    @Published var warning: String?
    @Published var noCaptions = false
    weak var webView: WKWebView?

    private var target: DubLanguage = .hi
    private var hinglish = true
    private var muteWhileSpeaking = true
    private var videoId: String
    private var started = false

    init(videoId: String) {
        self.videoId = videoId
        super.init()
        engine.playback = self
    }

    func configure(state: AppState) {
        target = state.target
        if state.target == .hi { VoiceLibrary.warmUp(state.voiceIDs["hi"]) }
        hinglish = state.hinglish
        muteWhileSpeaking = state.ytMuteWhileSpeaking
        engine.language = state.target
        engine.voiceMode = .narrator // no audio access inside the web player, so no pitch
        engine.originalLevel = 0
        engine.autoSlow = state.autoSlow
        engine.preferredVoiceID = state.voiceIDs[state.target.rawValue].flatMap { $0.isEmpty ? nil : $0 }
        try? AVAudioSessionHelper.activate()
    }

    func makeWebView() -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: ScriptLoader.js("yt-hook"), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        ucc.addUserScript(WKUserScript(source: ScriptLoader.youtubePageScript(), injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        ucc.add(WeakScriptHandler(self), name: "vd")
        cfg.userContentController = ucc
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.load(URLRequest(url: URL(string: "https://m.youtube.com/watch?v=\(videoId)")!))
        webView = wv
        return wv
    }

    func close() {
        engine.shutdown()
        translator.stop()
        webView?.evaluateJavaScript("window.__vd && __vd.stop()")
        webView?.stopLoading()
    }

    func restart() {
        engine.stop()
        engine.setLines([])
        noCaptions = false
        warning = nil
        webView?.evaluateJavaScript("window.__vd && __vd.start('\(target.ytCode)')")
    }

    // MARK: DubPlayback

    func setOriginalLevel(_ level: Float) {
        guard muteWhileSpeaking else { return }
        // iOS web video has no volume control from script — only mute
        webView?.evaluateJavaScript("window.__vd && __vd.setMuted(\(level < 0.99 ? "true" : "false"))")
    }

    func setRate(_ rate: Float) {
        webView?.evaluateJavaScript("window.__vd && __vd.setRate(\(rate))")
    }

    // MARK: messages from the page

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any], let type = m["type"] as? String else { return }
        switch type {
        case "ready":
            if !started { started = true; restart() }
        case "status":
            status = m["text"] as? String ?? ""
        case "video":
            if let id = m["videoId"] as? String, !id.isEmpty, id != videoId {
                videoId = id
                restart()
            }
        case "tick":
            let t = (m["t"] as? NSNumber)?.doubleValue ?? 0
            let playing = (m["playing"] as? Bool) ?? false
            let ad = (m["ad"] as? Bool) ?? false
            engine.tick(time: t, playing: playing && !ad)
        case "audio":
            // YouTube has its own audio in the target language and switched to it — no dub needed.
            if (m["ok"] as? Bool) == true {
                engine.stop()
                engine.setLines([])
                noCaptions = false
                warning = nil
                status = "YouTube की अपनी \(target.hindiName) आवाज़ चल रही है — अलग डब की ज़रूरत नहीं।"
            }
        case "cues":
            Task { await handleCues(m) }
        default:
            break
        }
    }

    private struct Chunk { var start: Double; var end: Double; var text: String }

    private func chunks(_ any: Any?) -> [Chunk] {
        guard let arr = any as? [[String: Any]] else { return [] }
        return arr.compactMap { d in
            guard let s = (d["start"] as? NSNumber)?.doubleValue, let e = (d["end"] as? NSNumber)?.doubleValue,
                  let t = d["text"] as? String else { return nil }
            return Chunk(start: s, end: e, text: t)
        }
    }

    private func handleCues(_ m: [String: Any]) async {
        if (m["none"] as? Bool) == true {
            noCaptions = true
            status = ""
            return
        }
        let srcLang = m["srcLang"] as? String ?? ""
        let translated = (m["translated"] as? Bool) ?? false
        var lines = chunks(m["chunks"])
        let src = chunks(m["srcChunks"])
        var texts = lines.map(\.text)

        if !translated && !LangUtil.same(srcLang, target.rawValue) {
            // YouTube did not translate: do it on the phone
            status = "फोन पर अनुवाद कर रहा हूँ…"
            if await translator.prepare(source: LangUtil.appleLanguage(fromWhisper: srcLang), target: target.localeLanguage) {
                do {
                    var out: [String] = []
                    for batch in stride(from: 0, to: texts.count, by: 40) {
                        out += try await translator.translate(Array(texts[batch..<min(texts.count, batch + 40)]))
                    }
                    texts = out
                } catch {
                    warning = "अनुवाद नहीं हो पाया — मूल भाषा में बोल रहा हूँ।"
                }
            } else {
                warning = "इस भाषा का अनुवाद उपलब्ध नहीं — मूल भाषा में बोल रहा हूँ।"
            }
        }
        if target == .hi && hinglish {
            let english = LangUtil.same(srcLang, "en")
            texts = texts.enumerated().map { i, t in
                guard english else { return Hinglish.shared.convert(t, english: nil) }
                // the English lines that overlap this Hindi line in time
                let l = lines[i]
                let en = src.filter { $0.end > l.start + 0.05 && $0.start < l.end - 0.05 }.map(\.text).joined(separator: " ")
                return Hinglish.shared.convert(t, english: en)
            }
        }
        for i in lines.indices { lines[i].text = texts[i] }
        engine.setLines(lines.enumerated().map { i, c in
            DubLine(id: i, start: c.start, end: c.end, source: i < src.count ? src[i].text : "", text: c.text, pitch: nil)
        })
        status = ""
    }

    // MARK: navigation

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // keep YouTube's "open in app" links inside the page
        if let url = navigationAction.request.url, let scheme = url.scheme?.lowercased(),
           !["http", "https", "about", "blob", "data"].contains(scheme) {
            return .cancel
        }
        return .allow
    }
}

enum AVAudioSessionHelper {
    static func activate() throws {
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try s.setActive(true)
    }
}

struct WebViewHost: UIViewRepresentable {
    let make: () -> WKWebView
    func makeUIView(context: Context) -> WKWebView { make() }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct YouTubeDubView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var session: YouTubeDubSession

    init(videoId: String) {
        _session = StateObject(wrappedValue: YouTubeDubSession(videoId: videoId))
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                WebViewHost { session.makeWebView() }
                VStack(alignment: .leading, spacing: 4) {
                    DubStatusPill(
                        engine: session.engine,
                        dubEnabled: !session.noCaptions,
                        waitingForDub: !session.status.isEmpty && session.engine.lines.isEmpty,
                        targetLanguage: state.target
                    )
                    if state.showDubLag {
                        DubLagOverlay(engine: session.engine)
                    }
                }
                .padding(10)
                .allowsHitTesting(false)
            }
            DubStrip(engine: session.engine, status: session.status, warning: session.warning,
                     note: session.noCaptions ? "इस वीडियो में सबटाइटल नहीं हैं, इसलिए YouTube पर डब नहीं हो सकता। वीडियो डाउनलोड करके “फाइल से चलाएँ” से खोलें — तब फोन खुद सुनकर अनुवाद करेगा।" : nil)
        }
        .background(Theme.deep.ignoresSafeArea())
        .translationHost(session.translator)
        .navigationTitle("YouTube · \(state.target.hindiName)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                LanguageMenu { session.configure(state: state); session.restart() }
            }
        }
        .keepScreenAwake()
        .onAppear { session.configure(state: state) }
        .onDisappear { session.close() }
    }
}
