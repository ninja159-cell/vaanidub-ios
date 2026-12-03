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
/// Priority in Auto mode: always prefers YouTube's own CC (Source 1); if burned-in screen subtitles
/// also exist, shows the "स्क्रीन पर भी सबटाइटल मिले — बदलें?" hint; if no YouTube CC exists,
/// falls back to on-screen Apple Vision OCR (`WKWebView.takeSnapshot(configuration:)` ~3 fps).
@MainActor
final class YouTubeDubSession: NSObject, ObservableObject, DubPlayback, WKScriptMessageHandler, WKNavigationDelegate {
    let engine = DubEngine()
    let translator = TranslatorBridge()
    let transport = PlayerTransport()

    @Published var status = "YouTube खुल रहा है…"
    @Published var warning: String?
    @Published var noCaptions = false
    @Published var dubEnabled = true
    @Published var userSpeed: Float = 1.0

    // Subtitle source selection, track picker & screen-subtitles hint
    @Published var sourceChoice: SubtitleSourceChoice = .auto
    @Published var activeSource: ActiveSubtitleSource = .none
    @Published var availableTracks: [SubtitleTrackOption] = []
    @Published var selectedTrackID: String? = nil
    @Published var screenSubtitlesAlsoFound = false
    @Published var screenHintDismissed = false

    var showScreenHint: Bool {
        screenSubtitlesAlsoFound && !screenHintDismissed && activeSource == .youtubeCC
    }

    weak var webView: WKWebView?
    var onFullscreenRequest: ((Bool?) -> Void)? // nil = toggle, true = enter, false = exit
    private(set) var isInFullScreen = false

    private weak var appState: AppState?
    private var target: DubLanguage = .hi
    private var ocrLanguage: OCRLanguageOption = .auto
    private var hinglish = true
    private var muteWhileSpeaking = true
    private(set) var videoId: String
    private var started = false

    private var sessionGen = 0
    private var cuesTask: Task<Void, Never>?
    private var ocrTask: Task<Void, Never>?
    private var ccLinesLoaded = false
    private var screenProbeTask: Task<Void, Never>?
    private let liveOCR = LiveOCREmitter()
    private var ocrNextID = 100_000
    private var ocrPrepared = false
    private var ocrCanTranslate = false
    private var ocrDetectedLang: String? = nil

    private var lastTickTime: Double = 0
    private var isVideoPlaying = false
    private var isAdPlaying = false
    private var videoRect: CGRect = .zero
    private var engineRate: Float = 1.0

    init(videoId: String) {
        self.videoId = videoId
        super.init()
        engine.playback = self
        // a language download retried from the on-screen notice worked: start the dub over
        translator.onReadyAfterRetry = { [weak self] in self?.restart() }
    }

    func configure(state: AppState) {
        appState = state
        target = state.target
        ocrLanguage = state.ocrLanguage
        VoiceLibrary.warmUp(state.voiceIDs[state.target.rawValue], for: state.target)
        hinglish = state.hinglish
        muteWhileSpeaking = state.ytMuteWhileSpeaking
        engine.language = state.target
        engine.voiceMode = .narrator // no audio access inside the web player, so no pitch
        engine.originalLevel = Float(state.origVolume)
        engine.autoSlow = state.autoSlow
        engine.preferredVoiceID = state.voiceIDs[state.target.rawValue].flatMap { $0.isEmpty ? nil : $0 }
        engine.userSpeed = userSpeed
        engine.timingOffset = state.dubOffset
        try? AVAudioSessionHelper.activate()
    }

    func makeWebView() -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.isElementFullscreenEnabled = false
        let ucc = WKUserContentController()
        // Inject fullscreen interceptor at document start in ALL frames so YouTube never opens native AVKit fullscreen
        ucc.addUserScript(WKUserScript(source: ScriptLoader.js("fs-hook"), injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(source: ScriptLoader.js("yt-hook"), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        ucc.addUserScript(WKUserScript(source: ScriptLoader.youtubePageScript(), injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        ucc.add(WeakScriptHandler(self), name: "vd")
        cfg.userContentController = ucc
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.isOpaque = false
        wv.backgroundColor = .black
        wv.scrollView.backgroundColor = .black
        wv.load(URLRequest(url: URL(string: "https://m.youtube.com/watch?v=\(videoId)")!))
        webView = wv
        return wv
    }

    // MARK: Fullscreen transport (YouTube-style controls drawn by the app)

    func transportTogglePlay() {
        webView?.evaluateJavaScript("window.__vd && __vd.togglePlay && __vd.togglePlay()")
    }

    func transportSeek(by seconds: Double) {
        let target = max(0, lastTickTime + seconds)
        transport.time = target
        webView?.evaluateJavaScript("window.__vd && __vd.seekBy && __vd.seekBy(\(seconds))")
    }

    func transportSeek(to seconds: Double) {
        let target = max(0, seconds)
        transport.time = target
        webView?.evaluateJavaScript("window.__vd && __vd.seekTo && __vd.seekTo(\(target))")
    }

    func transportLoadQualities() {
        webView?.evaluateJavaScript("window.__vd && __vd.qualities ? __vd.qualities() : []") { [weak self] result, _ in
            let list: [String] = ((result as? [String]) ?? []).filter { !$0.isEmpty }
            Task { @MainActor [weak self] in
                self?.transport.qualities = list
            }
        }
    }

    func transportSetQuality(_ q: String) {
        let safe = q.replacingOccurrences(of: "'", with: "")
        webView?.evaluateJavaScript("window.__vd && __vd.setQuality && __vd.setQuality('\(safe)')")
    }

    func setFullScreenState(_ on: Bool) {
        isInFullScreen = on
        if on {
            // Stop background screen-subtitle probe in fullscreen to prevent snapshot stalls
            screenProbeTask?.cancel()
            screenProbeTask = nil
        }
        webView?.evaluateJavaScript("window.__vdSetAppFullscreen && __vdSetAppFullscreen(\(on ? "true" : "false"))")
        // Re-activate audio session & re-assert ducking after fullscreen layout/orientation change
        try? AVAudioSessionHelper.activate()
        engine.handleAudioSessionOrEngineRecovered()
        webView?.evaluateJavaScript("window.__vd && __vd.reassertDuck && __vd.reassertDuck()")
    }

    func close() {
        sessionGen += 1
        cuesTask?.cancel(); cuesTask = nil
        ocrTask?.cancel(); ocrTask = nil
        screenProbeTask?.cancel(); screenProbeTask = nil
        engine.playback = nil
        engine.shutdown()
        translator.stop()
        webView?.evaluateJavaScript("window.__vd && __vd.stop()")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "vd")
        webView?.navigationDelegate = nil
        webView?.stopLoading()
    }

    private func cancelActivePipelines() {
        sessionGen += 1
        ccLinesLoaded = false
        cuesTask?.cancel(); cuesTask = nil
        ocrTask?.cancel(); ocrTask = nil
        screenProbeTask?.cancel(); screenProbeTask = nil
        ocrPrepared = false
        ocrCanTranslate = false
        ocrDetectedLang = (ocrLanguage == .auto) ? nil : ocrLanguage.rawValue
        let emitter = liveOCR
        Task { await emitter.reset() }
    }

    func restart() {
        cancelActivePipelines()
        engine.stop()
        engine.setLines([])
        noCaptions = false
        warning = nil
        activeSource = .none

        guard dubEnabled else {
            status = "डब बंद है"
            webView?.evaluateJavaScript("window.__vd && __vd.setMuted(false)")
            return
        }

        let gen = sessionGen
        switch sourceChoice {
        case .screenOCR:
            startYouTubeOCRLoop(gen: gen, explicitChoice: true)
        case .whisper:
            status = ""
            warning = "YouTube वीडियो में 'आवाज़ से (Whisper)' सीधे उपलब्ध नहीं है — कृपया 'YouTube सबटाइटल' या 'स्क्रीन पर लिखे सबटाइटल' चुनें।"
        case .auto, .textSubtitles:
            let wantedTrack = (sourceChoice == .textSubtitles ? (selectedTrackID ?? "auto") : "auto")
            let escapedTrack = wantedTrack.replacingOccurrences(of: "'", with: "\\'")
            webView?.evaluateJavaScript("window.__vd && __vd.start('\(target.ytCode)', '\(escapedTrack)')")
        }
    }

    func setDubEnabled(_ on: Bool) {
        dubEnabled = on
        if !on {
            cancelActivePipelines()
            engine.stop()
            webView?.evaluateJavaScript("window.__vd && __vd.setMuted(false)")
            status = "डब बंद है"
        } else {
            restart()
        }
    }

    func selectSource(_ choice: SubtitleSourceChoice, state: AppState) {
        configure(state: state)
        sourceChoice = choice
        if choice == .screenOCR { screenHintDismissed = true }
        restart()
    }

    func selectTrack(_ trackID: String, state: AppState) {
        configure(state: state)
        selectedTrackID = trackID
        sourceChoice = .textSubtitles
        restart()
    }

    func selectOCRLanguage(_ lang: OCRLanguageOption, state: AppState) {
        state.ocrLanguage = lang
        ocrLanguage = lang
        if activeSource == .screenOCR || sourceChoice == .screenOCR {
            restart()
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
        muteWhileSpeaking = vol < 0.95
        state.ytMuteWhileSpeaking = muteWhileSpeaking
        if !muteWhileSpeaking {
            webView?.evaluateJavaScript("window.__vd && __vd.setMuted(false)")
        }
    }

    func setDubOffset(_ offset: Double, state: AppState) {
        state.dubOffset = offset
        engine.timingOffset = offset
    }

    func setUserSpeed(_ speed: Float) {
        userSpeed = speed
        engine.userSpeed = speed
        applyCombinedRate()
    }

    func dismissScreenHint() {
        screenHintDismissed = true
    }

    private func applyCombinedRate() {
        let combined = max(0.25, min(3.0, userSpeed * engineRate))
        webView?.evaluateJavaScript("window.__vd && __vd.setRate(\(combined))")
    }

    // MARK: DubPlayback

    func setOriginalLevel(_ level: Float) {
        guard muteWhileSpeaking, dubEnabled else { return }
        // iOS web video has no volume control from script — only mute
        webView?.evaluateJavaScript("window.__vd && __vd.setMuted(\(level < 0.99 ? "true" : "false"))")
    }

    func setRate(_ rate: Float) {
        engineRate = rate
        applyCombinedRate()
    }

    // MARK: Messages from YouTube Page

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any], let type = m["type"] as? String else { return }
        switch type {
        case "ready":
            if !started { started = true; restart() }
            let savedSpeed = Float(AppState.savedVideoSpeed)
            if abs(savedSpeed - 1) > 0.01, abs(userSpeed - 1) < 0.01 { setUserSpeed(savedSpeed) } else if abs(userSpeed - 1) > 0.01 { applyCombinedRate() }
        case "status":
            if sourceChoice != .screenOCR && dubEnabled {
                status = m["text"] as? String ?? ""
            }
        case "video":
            if let id = m["videoId"] as? String, !id.isEmpty, id != videoId {
                videoId = id
                availableTracks = []
                selectedTrackID = nil
                screenSubtitlesAlsoFound = false
                screenHintDismissed = false
                restart()
            }
        case "tick":
            let t = (m["t"] as? NSNumber)?.doubleValue ?? 0
            let playing = (m["playing"] as? Bool) ?? false
            let ad = (m["ad"] as? Bool) ?? false
            if let vr = m["videoRect"] as? [String: Any],
               let x = (vr["x"] as? NSNumber)?.doubleValue,
               let y = (vr["y"] as? NSNumber)?.doubleValue,
               let w = (vr["w"] as? NSNumber)?.doubleValue,
               let h = (vr["h"] as? NSNumber)?.doubleValue,
               w > 40, h > 40 {
                videoRect = CGRect(x: x, y: y, width: w, height: h)
            }
            if lastTickTime > 0 && abs(t - lastTickTime) > 2.2 {
                let emitter = liveOCR
                Task { await emitter.reset() }
            }
            lastTickTime = t
            isVideoPlaying = playing
            isAdPlaying = ad
            let dur = (m["d"] as? NSNumber)?.doubleValue ?? 0
            transport.update(time: t, duration: dur, playing: playing, ad: ad)
            if dubEnabled {
                engine.tick(time: t, playing: playing && !ad)
            }
        case "audio":
            if (m["ok"] as? Bool) == true && sourceChoice == .auto {
                cancelActivePipelines()
                engine.stop()
                engine.setLines([])
                noCaptions = false
                warning = nil
                activeSource = .youtubeCC
                status = "YouTube की अपनी \(target.hindiName) आवाज़ चल रही है — अलग डब की ज़रूरत नहीं।"
            }
        case "fullscreen":
            if (m["toggle"] as? Bool) == true {
                onFullscreenRequest?(nil)
            } else if let enter = m["enter"] as? Bool {
                onFullscreenRequest?(enter)
            } else {
                onFullscreenRequest?(true)
            }
        case "nativeFullscreenEnded":
            try? AVAudioSessionHelper.activate()
            engine.handleAudioSessionOrEngineRecovered()
            webView?.evaluateJavaScript("window.__vd && __vd.reassertDuck && __vd.reassertDuck()")
        case "domcue":
            // Captions the YouTube player is drawing, sent while its caption file could not be
            // caught: exact text, so they take over from screen OCR until the file arrives.
            guard dubEnabled, !ccLinesLoaded, sourceChoice != .screenOCR, sourceChoice != .whisper,
                  let text = m["text"] as? String, !text.isEmpty else { break }
            if ocrTask != nil { ocrTask?.cancel(); ocrTask = nil }
            if activeSource != .youtubeCC {
                activeSource = .youtubeCC
                noCaptions = false
                status = "YouTube के दिख रहे सबटाइटल से डब कर रहा हूँ…"
            }
            let start = (m["start"] as? Double) ?? lastTickTime
            let lang = (m["lang"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if let lang, LangUtil.same(lang, target.rawValue) {
                // already in the dub language (the player translated it): no translation step
                guard let cleaned = SubtitleTextCleaner.cleanSDH(text), !cleaned.isEmpty else { break }
                let gen = sessionGen
                let end = (m["end"] as? Double) ?? start + 2
                Task { @MainActor [weak self] in
                    guard let self, gen == self.sessionGen else { return }
                    var out = cleaned.speechText
                    if self.target == .hi && self.hinglish { out = await Hinglish.shared.convertAsync(out, english: nil) }
                    guard gen == self.sessionGen else { return }
                    self.engine.append([DubLine(id: self.ocrNextID, start: start, end: end, source: cleaned.displayText,
                                                text: out, pitch: nil, speakable: !cleaned.isTagOnly)])
                    self.ocrNextID += 1
                    self.engine.tick(time: self.lastTickTime, playing: self.isVideoPlaying && !self.isAdPlaying)
                }
                break
            }
            let cue = OCRCue(start: start, end: (m["end"] as? Double) ?? start + 2, text: text, isTop: false)
            let gen = sessionGen
            Task { @MainActor [weak self] in await self?.ingestOCRCue(cue, inferredLang: lang, gen: gen) }
        case "cues":
            let gen = sessionGen
            cuesTask?.cancel()
            cuesTask = Task { @MainActor [weak self] in
                await self?.handleCues(m, gen: gen)
            }
        default:
            break
        }
    }

    private struct Chunk: Sendable {
        var start: Double
        var end: Double
        var text: String
        var tagOnly: Bool
    }

    private struct CleanedYTItem: Sendable {
        let start: Double
        let end: Double
        let sourceDisplay: String
        let speech: String
        let speakable: Bool
    }

    nonisolated private static func parseChunks(_ raw: [[String: Any]]?) -> [Chunk] {
        guard let arr = raw else { return [] }
        return arr.compactMap { d in
            guard let s = (d["start"] as? NSNumber)?.doubleValue,
                  let e = (d["end"] as? NSNumber)?.doubleValue,
                  let t = d["text"] as? String else { return nil }
            let tag = (d["tagOnly"] as? Bool) ?? false
            return Chunk(start: s, end: e, text: t, tagOnly: tag)
        }
    }

    private func parseTrackOptions(_ any: Any?) -> [SubtitleTrackOption] {
        guard let arr = any as? [[String: Any]] else { return [] }
        return arr.compactMap { d in
            guard let id = d["id"] as? String, !id.isEmpty else { return nil }
            let title = (d["title"] as? String) ?? id
            let lang = d["lang"] as? String
            return SubtitleTrackOption(id: id, title: title, language: lang, isImageTrack: false)
        }
    }

    private func handleCues(_ m: [String: Any], gen: Int) async {
        guard gen == sessionGen, !Task.isCancelled, dubEnabled else { return }
        if sourceChoice == .screenOCR { return }

        let parsedTracks = parseTrackOptions(m["tracks"])
        if !parsedTracks.isEmpty { availableTracks = parsedTracks }
        if let tid = m["trackId"] as? String, !tid.isEmpty { selectedTrackID = tid }

        if (m["none"] as? Bool) == true {
            if sourceChoice == .auto {
                // Auto fallback: no YouTube CC -> switch automatically to on-screen Vision OCR!
                startYouTubeOCRLoop(gen: gen, explicitChoice: false)
                return
            }
            noCaptions = true
            activeSource = .none
            status = ""
            return
        }

        let srcLang = m["srcLang"] as? String ?? ""
        let translated = (m["translated"] as? Bool) ?? false
        // Extract sendable value arrays before offloading heavy SDH cleaning off MainActor
        let rawChunks = Self.parseChunks(m["chunks"] as? [[String: Any]])
        let srcChunks = Self.parseChunks(m["srcChunks"] as? [[String: Any]])

        // Run unified SDH cleanup across every YouTube chunk OFF the main thread
        let items: [CleanedYTItem] = await Task.detached(priority: .userInitiated) {
            var out: [CleanedYTItem] = []
            out.reserveCapacity(rawChunks.count)
            for (i, c) in rawChunks.enumerated() {
                let origText = i < srcChunks.count ? srcChunks[i].text : c.text
                if c.tagOnly {
                    out.append(CleanedYTItem(start: c.start, end: c.end, sourceDisplay: origText, speech: "", speakable: false))
                    continue
                }
                if let cleaned = SubtitleTextCleaner.cleanSDH(c.text) {
                    out.append(CleanedYTItem(
                        start: c.start,
                        end: c.end,
                        sourceDisplay: origText,
                        speech: cleaned.speechText,
                        speakable: !cleaned.isTagOnly
                    ))
                }
            }
            return out
        }.value

        guard gen == sessionGen, !Task.isCancelled else { return }

        let speakableIndices = items.indices.filter { items[$0].speakable && !items[$0].speech.isEmpty }
        let allTexts = speakableIndices.map { items[$0].speech }
        let srcKind = m["kind"] as? String ?? ""
        let srcLocale = LangUtil.appleLanguage(fromWhisper: srcLang)

        // Decide once how the lines get their final words; the work itself is done in small
        // batches, starting where the video is now, so long videos (1–3 h) start dubbing in
        // seconds instead of after every line of the whole video has been translated.
        // YouTube translates auto-generated captions cue-by-cue (half sentences), which gives wrong
        // words: when the phone already has the on-device models, translate whole sentences instead.
        var refineASR = false
        if translated && srcKind == "asr" && !LangUtil.same(srcLang, target.rawValue) && !allTexts.isEmpty,
           await translator.isInstalled(source: srcLocale, target: target.localeLanguage) {
            refineASR = await translator.prepare(source: srcLocale, target: target.localeLanguage)
        }
        var deviceTranslate = false
        if !translated && !LangUtil.same(srcLang, target.rawValue) && !allTexts.isEmpty {
            status = "फोन पर अनुवाद कर रहा हूँ…"
            deviceTranslate = await translator.prepare(source: srcLocale, target: target.localeLanguage)
            if !deviceTranslate { warning = "इस भाषा का अनुवाद उपलब्ध नहीं — मूल भाषा में बोल रहा हूँ।" }
        }
        guard gen == sessionGen, !Task.isCancelled else { return }
        let useHinglish = target == .hi && hinglish
        let srcIsEnglish = LangUtil.same(srcLang, "en")

        // Final words for some speakable positions (indices into speakableIndices).
        func finish(_ positions: [Int]) async -> [DubLine]? {
            var texts = positions.map { allTexts[$0] }
            if refineASR {
                let srcTexts: [String] = positions.map { pos in
                    let raw = items[speakableIndices[pos]].sourceDisplay
                    return SubtitleTextCleaner.cleanSDH(raw)?.speechText ?? raw
                }
                var out: [String] = []
                var ok = true
                for b in stride(from: 0, to: srcTexts.count, by: 40) {
                    guard gen == sessionGen, !Task.isCancelled else { return nil }
                    do { out += try await translator.translate(Array(srcTexts[b..<min(srcTexts.count, b + 40)])) } catch { ok = false; break }
                }
                if ok && out.count == texts.count {
                    texts = zip(out, texts).map { pair in
                        let t = pair.0.trimmingCharacters(in: .whitespacesAndNewlines)
                        return t.isEmpty ? pair.1 : t
                    }
                } else {
                    refineASR = false          // YouTube's own translation is used from here on
                }
            }
            if deviceTranslate {
                do {
                    var out: [String] = []
                    for b in stride(from: 0, to: texts.count, by: 40) {
                        guard gen == sessionGen, !Task.isCancelled else { return nil }
                        out += try await translator.translate(Array(texts[b..<min(texts.count, b + 40)]))
                    }
                    if out.count == texts.count { texts = out }
                } catch is CancellationError {
                    return nil
                } catch {
                    deviceTranslate = false
                    warning = "अनुवाद नहीं हो पाया — मूल भाषा में बोल रहा हूँ।"
                }
            }
            guard gen == sessionGen, !Task.isCancelled else { return nil }
            if useHinglish {
                let current = texts
                let inputs: [(hindi: String, english: String?)] = positions.enumerated().map { k, pos in
                    let l = items[speakableIndices[pos]]
                    guard srcIsEnglish else { return (current[k], nil) }
                    let en = srcChunks.filter { $0.end > l.start + 0.05 && $0.start < l.end - 0.05 }.map(\.text).joined(separator: " ")
                    return (current[k], en)
                }
                texts = await Hinglish.shared.convertBatch(inputs)
            }
            guard gen == sessionGen, !Task.isCancelled else { return nil }
            return positions.enumerated().compactMap { k, pos in
                let itemIdx = speakableIndices[pos]
                let item = items[itemIdx]
                let t = (k < texts.count ? texts[k] : item.speech).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return nil }
                return DubLine(id: itemIdx, start: item.start, end: item.end, source: item.sourceDisplay, text: t, pitch: nil, speakable: true)
            }
        }

        // Display-only tag lines ([music] etc.) go in at once.
        let tagLines: [DubLine] = items.enumerated().compactMap { i, item in
            guard !item.speakable, !item.sourceDisplay.isEmpty else { return nil }
            return DubLine(id: i, start: item.start, end: item.end, source: item.sourceDisplay, text: item.sourceDisplay, pitch: nil, speakable: false)
        }

        // Order: what is about to play first, then the rest of the video, then what was skipped.
        let now = max(0, lastTickTime)
        let ahead = speakableIndices.indices.filter { items[speakableIndices[$0]].end >= now - 1 }
        let behind = speakableIndices.indices.filter { items[speakableIndices[$0]].end < now - 1 }
        let firstCut = ahead.firstIndex { items[speakableIndices[$0]].start > now + 75 } ?? ahead.count
        let firstBatch = Array(ahead.prefix(max(firstCut, min(ahead.count, 24))))
        let rest = Array(ahead.dropFirst(firstBatch.count)) + behind

        guard let first = await finish(firstBatch) else { return }
        guard gen == sessionGen, !Task.isCancelled else { return }
        // Captions arrived late (after the automatic screen-OCR fallback started): CC wins.
        if sourceChoice == .auto, ocrTask != nil { ocrTask?.cancel(); ocrTask = nil }
        activeSource = .youtubeCC
        noCaptions = false
        ccLinesLoaded = true
        engine.setLines(tagLines + first)
        status = ""

        // Background probe: only if not in fullscreen and not already dismissed
        if !isInFullScreen && !screenHintDismissed {
            startBackgroundScreenProbe(gen: gen)
        }

        // The rest of the video, in batches, added without interrupting what is playing.
        for b in stride(from: 0, to: rest.count, by: 80) {
            guard gen == sessionGen, !Task.isCancelled, sourceChoice != .screenOCR else { return }
            guard let more = await finish(Array(rest[b..<min(rest.count, b + 80)])) else { return }
            guard gen == sessionGen, !Task.isCancelled, sourceChoice != .screenOCR else { return }
            engine.mergeLines(more)
        }
    }

    // MARK: - YouTube On-Screen Vision OCR (`WKWebView.takeSnapshot(configuration:)` ~3 fps)

    private func effectiveVideoRect(in webView: WKWebView) -> CGRect {
        if videoRect.width >= 80 && videoRect.height >= 60 {
            return videoRect
        }
        let b = webView.bounds
        return CGRect(x: 0, y: 0, width: b.width, height: min(b.height, b.width * 9.0 / 16.0))
    }

    private func startBackgroundScreenProbe(gen: Int) {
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
                guard !Task.isCancelled, gen == self.sessionGen, self.activeSource == .youtubeCC, !self.isInFullScreen, self.ocrTask == nil else { return }
                guard self.isVideoPlaying, !self.isAdPlaying, let wv = self.webView else { continue }
                let vr = self.effectiveVideoRect(in: wv)
                guard let snap = await WebViewOCRSampler.captureBand(
                    webView: wv, videoRect: vr, topFraction: 0.70, heightFraction: 0.30
                ) else { continue }

                let found = await Task.detached(priority: .utility) { () -> Bool in
                    guard let extracted = VisionOCR.extractRGBA(from: snap.cgImage) else { return false }
                    let rgba = extracted.bytes
                    let bw = extracted.width
                    let bh = extracted.height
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

    private func startYouTubeOCRLoop(gen: Int, explicitChoice: Bool) {
        screenProbeTask?.cancel()
        screenProbeTask = nil
        ocrTask?.cancel()
        activeSource = .screenOCR
        noCaptions = false
        status = explicitChoice
            ? "स्क्रीन पर लिखे सबटाइटल पढ़ रहा हूँ…"
            : "YouTube CC नहीं मिला — स्क्रीन पर लिखे सबटाइटल खोज रहा हूँ…"
        webView?.evaluateJavaScript("window.__vd && __vd.hideCaptions && __vd.hideCaptions()")

        let ocrLang = ocrLanguage
        ocrTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.liveOCR.reset()
            var frameCount = 0
            while !Task.isCancelled && gen == self.sessionGen && self.dubEnabled {
                if self.isVideoPlaying && !self.isAdPlaying, let wv = self.webView {
                    let vr = self.effectiveVideoRect(in: wv)
                    let tNow = self.lastTickTime
                    if let snap = await WebViewOCRSampler.captureBand(
                        webView: wv, videoRect: vr, topFraction: 0.70, heightFraction: 0.30
                    ) {
                        let detected = self.ocrDetectedLang
                        let res = await self.liveOCR.processBandImage(
                            snap.cgImage,
                            fullFrameHeight: snap.fullVideoHeightPixels,
                            at: tNow,
                            isTop: false,
                            ocrLanguage: ocrLang,
                            detectedLanguage: detected,
                            quality: .fast,
                            excludedRects: []
                        )
                        guard !Task.isCancelled, gen == self.sessionGen else { break }
                        if let cue = res.cue {
                            await self.ingestOCRCue(cue, inferredLang: res.detectedLanguage, gen: gen)
                        } else if frameCount % 2 == 0,
                                  let topSnap = await WebViewOCRSampler.captureBand(
                                    webView: wv, videoRect: vr, topFraction: 0.0, heightFraction: 0.20
                                  ) {
                            let topRes = await self.liveOCR.processBandImage(
                                topSnap.cgImage,
                                fullFrameHeight: topSnap.fullVideoHeightPixels,
                                at: tNow,
                                isTop: true,
                                ocrLanguage: ocrLang,
                                detectedLanguage: self.ocrDetectedLang,
                                quality: .fast,
                                excludedRects: []
                            )
                            guard !Task.isCancelled, gen == self.sessionGen else { break }
                            if let topCue = topRes.cue {
                                await self.ingestOCRCue(topCue, inferredLang: topRes.detectedLanguage, gen: gen)
                            }
                        }
                    }
                    frameCount += 1
                }
                try? await Task.sleep(nanoseconds: 330_000_000) // ~3 fps
            }
        }
    }

    private func ingestOCRCue(_ cue: OCRCue, inferredLang: String?, gen: Int) async {
        guard gen == sessionGen, !Task.isCancelled, dubEnabled else { return }
        guard let cleaned = SubtitleTextCleaner.cleanSDH(cue.text), !cleaned.isEmpty else { return }

        let now = lastTickTime
        if cleaned.isTagOnly {
            engine.append([DubLine(
                id: ocrNextID,
                start: now,
                end: now + 2.2,
                source: cleaned.displayText,
                text: cleaned.displayText,
                pitch: nil,
                speakable: false
            )])
            ocrNextID += 1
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
        guard gen == sessionGen, !Task.isCancelled else { return }

        var out = speech
        if ocrCanTranslate {
            out = (try? await translator.translate([speech]))?.first ?? speech
        }
        guard gen == sessionGen, !Task.isCancelled else { return }
        if target == .hi && hinglish {
            out = await Hinglish.shared.convertAsync(out, english: LangUtil.same(src, "en") ? speech : nil)
        }
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let dur = max(1.8, Double(trimmed.count) / max(8.0, target.charsPerSecond))
        let startT = max(0, lastTickTime)
        engine.append([DubLine(
            id: ocrNextID,
            start: startT,
            end: startT + dur,
            source: cleaned.displayText,
            text: trimmed,
            pitch: nil,
            speakable: true
        )])
        ocrNextID += 1
        status = ""
        engine.tick(time: lastTickTime, playing: isVideoPlaying && !isAdPlaying)
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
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
    @State private var isFullScreen = false
    @State private var fsShowControls = true
    @State private var orbPanelOpen = false
    @State private var fsHideTask: Task<Void, Never>?

    init(videoId: String) {
        _session = StateObject(wrappedValue: YouTubeDubSession(videoId: videoId))
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                WebViewHost { session.makeWebView() }
                    .ignoresSafeArea(edges: isFullScreen ? .all : [])

                if !isFullScreen {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            DubStatusPill(
                                engine: session.engine,
                                dubEnabled: session.dubEnabled && !session.noCaptions,
                                waitingForDub: session.dubEnabled && !session.status.isEmpty && session.engine.lines.isEmpty,
                                targetLanguage: state.target
                            )
                            if session.dubEnabled && session.activeSource != .none {
                                SourceBadgeView(activeSource: session.activeSource)
                            }
                        }
                        .allowsHitTesting(false)
                        if state.showDubLag && session.dubEnabled {
                            DubLagOverlay(engine: session.engine)
                        }
                    }
                    .padding(10)
                }

                if isFullScreen {
                    youtubeFullScreenOverlay
                }
            }

            if !isFullScreen {
                InlineSubtitleSourceBar(
                    sourceChoice: session.sourceChoice,
                    activeSource: session.activeSource,
                    availableTracks: session.availableTracks,
                    selectedTrackID: session.selectedTrackID,
                    ocrLanguage: state.ocrLanguage,
                    supportsWhisper: false,
                    showScreenHint: session.showScreenHint,
                    onSelectSource: { session.selectSource($0, state: state) },
                    onSelectTrack: { session.selectTrack($0, state: state) },
                    onSelectOCRLanguage: { session.selectOCRLanguage($0, state: state) },
                    onSwitchToScreen: { session.selectSource(.screenOCR, state: state) },
                    onDismissHint: { session.dismissScreenHint() }
                )

                DubStrip(
                    engine: session.engine,
                    status: session.status,
                    warning: session.warning,
                    note: session.noCaptions ? "इस वीडियो में YouTube सबटाइटल नहीं मिले — स्रोत में 'स्क्रीन पर लिखे सबटाइटल' आज़माएँ या वीडियो डाउनलोड करके चलाएँ।" : nil,
                    captionMode: state.captionMode,
                    activeSource: session.activeSource
                )
            }
        }
        .background(isFullScreen ? Color.black.ignoresSafeArea() : Theme.deep.ignoresSafeArea())
        .translationHost(session.translator)
        .navigationTitle("YouTube · \(state.target.hindiName)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isFullScreen ? .hidden : .visible, for: .navigationBar)
        .toolbar(isFullScreen ? .hidden : .visible, for: .tabBar)
        .statusBarHidden(isFullScreen)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    state.presentYouTubeDownload(session.videoId)
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .frame(minWidth: 36, minHeight: 44)
                }
                .accessibilityLabel("Download YouTube video")

                LanguageMenu { session.configure(state: state); session.restart() }
                Button {
                    enterFullScreen()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .frame(minWidth: 36, minHeight: 44)
                }
                .accessibilityLabel("Fullscreen")
            }
        }
        .keepScreenAwake()
        .onChange(of: orbPanelOpen) { _, open in
            if !open && isFullScreen { scheduleHideFS() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            if isFullScreen && UIDevice.current.orientation == .portrait && !orbPanelOpen {
                // Allow natural exit when user rotates phone back upright
                exitFullScreen()
            } else {
                session.engine.reassertDuckNow()
            }
        }
        .onAppear {
            session.configure(state: state)
            session.onFullscreenRequest = { enter in
                if let enter {
                    if enter { enterFullScreen() } else { exitFullScreen() }
                } else {
                    if isFullScreen { exitFullScreen() } else { enterFullScreen() }
                }
            }
        }
        .onDisappear {
            fsHideTask?.cancel()
            fsHideTask = nil
            if isFullScreen {
                OrientationHelper.setFullScreen(false)
            }
            session.onFullscreenRequest = nil
            session.close()
        }
    }

    private var youtubeFullScreenOverlay: some View {
        ZStack {
            // Tap anywhere: show/hide the player controls (like YouTube). Double-tap left/right: ∓10 s.
            // Turns itself off during ads so YouTube's own "Skip ad" button stays tappable.
            FullscreenTapLayer(
                transport: session.transport,
                onSingleTap: {
                    withAnimation(.easeOut(duration: 0.18)) { fsShowControls.toggle() }
                    if fsShowControls { scheduleHideFS() }
                },
                onDoubleTap: { leftSide in
                    session.transportSeek(by: leftSide ? -10 : 10)
                    fsShowControls = true
                    scheduleHideFS()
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
                                    exitFullScreen()
                                }
                            }
                    )
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.18)) { fsShowControls.toggle() }
                        if fsShowControls { scheduleHideFS() }
                    }
                Spacer()
            }

            if fsShowControls {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Button {
                            exitFullScreen()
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
                        if session.dubEnabled && session.activeSource != .none {
                            SourceBadgeView(activeSource: session.activeSource)
                        }
                        if session.dubEnabled && state.showDubLag {
                            DubLagOverlay(engine: session.engine)
                        }
                        Spacer()
                    }
                    if session.showScreenHint {
                        ScreenSubtitlesHintPill(
                            onSwitch: {
                                session.selectSource(.screenOCR, state: state)
                                scheduleHideFS()
                            },
                            onDismiss: {
                                session.dismissScreenHint()
                                scheduleHideFS()
                            }
                        )
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }

            // Isolated live caption overlay observing session.engine directly so Hindi captions always update in fullscreen!
            LiveCaptionOverlay(
                engine: session.engine,
                mode: state.captionMode,
                dubEnabled: session.dubEnabled,
                bottomPadding: fsShowControls ? 104 : 28
            )
            .allowsHitTesting(false)

            // YouTube-style controls: ⟲10, play/pause, ⟳10, time + seek bar, captions, settings, exit
            FullscreenTransportControls(
                transport: session.transport,
                visible: fsShowControls && !orbPanelOpen,
                captionsOn: state.captionMode != .off,
                speed: session.userSpeed,
                captionMode: state.captionMode,
                onTogglePlay: { session.transportTogglePlay() },
                onSeekBy: { session.transportSeek(by: $0) },
                onSeekTo: { session.transportSeek(to: $0) },
                onToggleCaptions: {
                    state.captionMode = (state.captionMode == .off) ? .translated : .off
                },
                onSelectSpeed: { session.setUserSpeed($0) },
                onSelectCaptionMode: { state.captionMode = $0 },
                onSelectQuality: { session.transportSetQuality($0) },
                onLoadQualities: { session.transportLoadQualities() },
                onExitFullScreen: { exitFullScreen() },
                onInteract: { scheduleHideFS() }
            )

            FullscreenAssistantOrb(
                controlsVisible: true,
                panelOpen: $orbPanelOpen,
                sourceChoice: session.sourceChoice,
                activeSource: session.activeSource,
                availableTracks: session.availableTracks,
                selectedTrackID: session.selectedTrackID,
                supportsWhisper: false,
                showScreenHint: session.showScreenHint,
                onSelectSource: { session.selectSource($0, state: state) },
                onSelectTrack: { session.selectTrack($0, state: state) },
                onDismissScreenHint: { session.dismissScreenHint() },
                onSelectOCRLanguage: { session.selectOCRLanguage($0, state: state) },
                dubEnabled: session.dubEnabled,
                onToggleDub: { session.setDubEnabled($0) },
                dubLanguage: state.target,
                onSelectLanguage: { newLang in
                    state.target = newLang
                    session.configure(state: state)
                    session.restart()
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
                statusText: !session.status.isEmpty
                    ? session.status
                    : (session.dubEnabled ? "YouTube डब चालू · \(state.target.hindiName)" : "डब बंद"),
                onCloseFullScreen: {
                    exitFullScreen()
                },
                onQuickDownload: {
                    state.presentYouTubeDownload(session.videoId)
                },
                onInteract: {
                    fsShowControls = true
                    scheduleHideFS()
                }
            )
        }
    }

    private func enterFullScreen() {
        guard !isFullScreen else {
            session.setFullScreenState(true)
            return
        }
        withAnimation(.easeOut(duration: 0.18)) {
            isFullScreen = true
            fsShowControls = true
        }
        session.setFullScreenState(true)
        OrientationHelper.setFullScreen(true)
        scheduleHideFS()
    }

    private func exitFullScreen() {
        guard isFullScreen else { return }
        orbPanelOpen = false
        withAnimation(.easeOut(duration: 0.18)) {
            isFullScreen = false
        }
        session.setFullScreenState(false)
        OrientationHelper.setFullScreen(false)
    }

    private func scheduleHideFS() {
        fsHideTask?.cancel()
        fsHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, !orbPanelOpen else { return }
            withAnimation(.easeOut(duration: 0.2)) { fsShowControls = false }
        }
    }
}


/// Full-screen tap catcher for the app's fullscreen video: single tap toggles the controls,
/// double tap on the left/right half seeks ∓10 s. Disabled while an ad is playing.
struct FullscreenTapLayer: View {
    @ObservedObject var transport: PlayerTransport
    var onSingleTap: () -> Void
    var onDoubleTap: (_ leftSide: Bool) -> Void

    var body: some View {
        GeometryReader { geo in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture(count: 2)
                        .onEnded { value in
                            onDoubleTap(value.location.x < geo.size.width / 2)
                        }
                        .exclusively(before: TapGesture(count: 1).onEnded { onSingleTap() })
                )
        }
        .ignoresSafeArea()
        .allowsHitTesting(!transport.isAd)
    }
}
