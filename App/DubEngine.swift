import AVFoundation
import Foundation
import os

struct DubLine: Identifiable, Equatable {
    let id: Int
    var start: Double
    var end: Double
    var source: String          // what was said (original language)
    var text: String            // what we say (target language) — or display tag when !speakable
    var pitch: Double?          // median F0 of the original speaker, Hz (for per-character voices)
    var speakable: Bool = true  // false for SDH tag-only lines ([MUSIC], (laughs), ♪…): shown, not dubbed
}

/// What the engine needs from a player (AVPlayer for files, VLC for MKV/AVI, WKWebView for web/YouTube).
@MainActor
protocol DubPlayback: AnyObject {
    func setOriginalLevel(_ level: Float)   // 0…1 volume of the original audio
    func setRate(_ rate: Float)             // playback speed factor (1 = normal)
}

enum VoiceCatalog {
    static func voices(for lang: DubLanguage) -> [AVSpeechSynthesisVoice] {
        let base = LangUtil.base(lang.ttsCode)
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { LangUtil.base($0.language) == base }
            .sorted { a, b in
                if a.quality.rawValue != b.quality.rawValue { return a.quality.rawValue > b.quality.rawValue }
                if a.language == lang.ttsCode && b.language != lang.ttsCode { return true }
                return a.name < b.name
            }
    }

    static func qualityName(_ v: AVSpeechSynthesisVoice) -> String {
        switch v.quality {
        case .premium: return "प्रीमियम"
        case .enhanced: return "बेहतर"
        default: return "सामान्य"
        }
    }

    static func genderName(_ v: AVSpeechSynthesisVoice) -> String {
        switch v.gender {
        case .male: return "पुरुष"
        case .female: return "महिला"
        default: return ""
        }
    }
}

/// Speaks dub lines in time with a playing video: pre-synthesizes upcoming lines ~40 s ahead
/// on a background queue (modeled on desktop ui/scheduler.js), caches PCM per line with its
/// gap-fitted speed factor, plays cached buffers immediately at line.start, and uses auto-slow
/// strictly as a last resort. Supports ±1 s timing offset and display-only SDH tag lines.
@MainActor
final class DubEngine: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var lines: [DubLine] = []
    @Published private(set) var current: DubLine?
    @Published private(set) var isSpeakingNow = false
    @Published private(set) var slowed = false

    // Debug lag metrics (Settings -> "डब लैग दिखाओ")
    @Published private(set) var avgLagSeconds: Double = 0
    @Published private(set) var lastLagDeltaSeconds: Double = 0
    @Published private(set) var prefetchedReadyCount: Int = 0
    @Published private(set) var spokenLineCount: Int = 0

    // Scheduler constants modeled on docs/desktop-reference/scheduler.js
    static let lookaheadWindow: Double = 40.0   // pre-synthesize up to 40 s ahead of playhead
    static let speakLead: Double = 0.12         // trigger cached buffer ~0.12 s before line.start
    private static let maxLateTol: Double = 1.35

    // Last-resort auto-slow tuning: with 40 s pre-synthesis + gap speed fitting, auto-slow only
    // engages when rapid overlapping dialogue genuinely runs well past the next line's slot.
    // Video slow-down (same trick as VaaniDub for Windows, scheduler.js `_adapt`): the video never
    // speeds up and never jumps. When the dialog is faster than the Hindi voice, the video is slowed
    // just enough (never below `minSlowFactor`) for the voice to finish as the video reaches the next
    // line, then eased back to normal speed once the voice is comfortably in time.
    static let minSlowFactor: Double = 0.85
    static let maxSynthSpeed: Double = 1.15
    private var slowFactor: Double = 1
    private var rateChangedWall: Double = 0
    private var okSinceWall: Double = 0
    private var lastRate: Float = 1
    // remaining-voice tracking for the current PCM line
    private var voiceDur: Double = 0
    private var voiceStartWall: Double = 0
    private var voicePausedAt: Double = 0
    private var voicePausedTotal: Double = 0

    weak var playback: DubPlayback?

    var language: DubLanguage = .hi { didSet { if oldValue != language { handleSettingsChange(resetVoiceMetrics: true) } } }
    var voiceMode: VoiceMode = .narrator { didSet { if oldValue != voiceMode { handleSettingsChange(resetVoiceMetrics: true) } } }
    var originalLevel: Float = 0.25 {
        didSet {
            if isSpeakingNow {
                playback?.setOriginalLevel(originalLevel)
            }
        }
    }
    var autoSlow = true
    var preferredVoiceID: String? { didSet { if oldValue != preferredVoiceID { handleSettingsChange(resetVoiceMetrics: true) } } }
    var userSpeed: Float = 1.0 {
        didSet {
            if abs(oldValue - userSpeed) > 0.04 {
                handleSettingsChange(resetVoiceMetrics: false)
            }
        }
    }
    /// User-adjustable dub timing offset in seconds (-1.0 ... +1.0). Positive = dub speaks later.
    var timingOffset: Double = 0.0 {
        didSet {
            let clamped = max(-1.0, min(1.0, timingOffset))
            if abs(clamped - timingOffset) > 0.0001 {
                timingOffset = clamped
                return
            }
            if abs(oldValue - timingOffset) > 0.001 {
                handleTimingOffsetChange()
            }
        }
    }

    // Pre-synthesis cache & cost estimator
    private struct CachedAudio {
        let lineID: Int
        let samples: [Float]
        let sampleRate: Int
        let factor: Double
        let settingsKey: String
        var duration: Double { sampleRate > 0 ? Double(samples.count) / Double(sampleRate) : 0 }
    }

    private enum SynthEntry {
        case ready(CachedAudio)
        case failed
    }

    private var cache: [Int: SynthEntry] = [:]
    private var playedIDs: Set<Int> = []
    private var synthGen = 0
    private var prefetchTask: Task<Void, Never>?
    private var inFlightID: Int?
    private var inFlightUrgent = false
    private(set) var secPerChar: Double?        // seconds of CPU synthesis per character
    private var learnedCharsPerSec: Double?     // natural speaking rate of current neural voice
    private var gateWaitStartedAt: Double?
    private var gatingLineID: Int?

    private static let logger = Logger(subsystem: "com.vaanidub.app", category: "DubEngine")

    // Playback state
    private let synth = AVSpeechSynthesizer()
    private let pcm = PCMPlayer()
    private var busy = false
    private var speakToken = 0
    private var speakTask: Task<Void, Never>?
    private var pendingSystemLine: DubLine?
    private var activeUtteranceID: ObjectIdentifier?
    private var next = 0
    private var lineByID: [Int: DubLine] = [:]
    private var lastRawTime: Double = -1
    private var lastTime: Double = -1
    private var lastTickWallTime: Double = 0
    private var lastPlayingState = false
    private var pausedByVideo = false
    private var restoreWork: DispatchWorkItem?
    private var lagSamples: [Double] = []

    // Resilience: periodic duck re-assertion (~1s) + 3s silent-audio self-check
    private var lastEvictWallTime: Double = 0
    private var lastDuckAssertWallTime: Double = 0
    private var lastAudioScheduledWallTime: Double = 0
    private var firstUnheardLineWallTime: Double = 0
    private var unheardLinesCount: Int = 0
    private var lastSelfRecoveryWallTime: Double = 0
    // Precise line start: instead of waiting for the next 250 ms video tick, a one-shot timer fires
    // so the dub sound comes out of the speaker exactly at line.start (output latency included).
    private var preciseWork: DispatchWorkItem?
    private var preciseLineID: Int?

    override init() {
        super.init()
        synth.delegate = self
        pcm.onRecovered = { [weak self] in
            self?.handleAudioSessionOrEngineRecovered()
        }
    }

    /// Re-activates audio session, resets stale playback state, resumes scheduler at current time,
    /// and re-applies original-audio ducking (called after fullscreen, rotation, interruption, or route change).
    func handleAudioSessionOrEngineRecovered() {
        try? AVAudioSessionHelper.activate()
        let hadStuckSpeech = busy && !pcm.isPlaying && !synth.isSpeaking && speakTask == nil
        if hadStuckSpeech {
            busy = false
            if isSpeakingNow { isSpeakingNow = false }
            current = nil
        }
        if lastTime >= 0 {
            resync(at: lastTime, keepSpeaking: speaking)
            pumpPrefetch(at: lastTime)
        }
        reassertDuckNow()
    }

    /// Re-applies ducking immediately (e.g. after entering/exiting fullscreen or rotation).
    func reassertDuckNow() {
        lastDuckAssertWallTime = CFAbsoluteTimeGetCurrent()
        if speaking || isSpeakingNow {
            playback?.setOriginalLevel(originalLevel)
        }
    }

    private func triggerSelfRecovery(reason: String) {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastSelfRecoveryWallTime > 4.0 else { return }
        lastSelfRecoveryWallTime = now
        firstUnheardLineWallTime = 0
        unheardLinesCount = 0
        Self.logger.warning("Audio self-check recovery triggered: \(reason, privacy: .public)")
        try? AVAudioSessionHelper.activate()
        silence()
        pcm.forceRecover()
        if lastTime >= 0 {
            // Allow the current line window to be re-tried if it is still active
            if let cur = current, cur.speakable, cur.end > lastTime + 0.3 {
                playedIDs.remove(cur.id)
            }
            current = nil
            resync(at: lastTime, keepSpeaking: false)
            pumpPrefetch(at: lastTime)
        }
        reassertDuckNow()
    }

    private var speaking: Bool { busy || synth.isSpeaking || pcm.isPlaying }

    private var currentSettingsKey: String {
        "\(language.rawValue)|\(voiceMode.rawValue)|\(preferredVoiceID ?? "")|\(String(format: "%.2f", userSpeed))"
    }

    private func shiftedTime(_ rawT: Double) -> Double {
        max(0, rawT - timingOffset)
    }

    // MARK: - Lines & Timeline Management

    /// Adds (or updates) lines while the dub keeps playing: nothing is silenced, the current
    /// line and already-synthesized audio stay. Used to stream the rest of a long video in.
    func mergeLines(_ more: [DubLine]) {
        guard !more.isEmpty else { return }
        for l in more {
            if let old = lineByID[l.id], old.text != l.text { cache.removeValue(forKey: l.id) }
            lineByID[l.id] = l
        }
        let sorted = lineByID.values.sorted { $0.start < $1.start }
        let curID = current?.id
        lines = sorted
        let anchor = max(lastTime, 0)
        if anchor > 0.5 {
            for l in more where l.speakable && l.end < anchor + 0.05 { playedIDs.insert(l.id) }
        }
        // keep `next` pointing at the first line still to come, without touching what is speaking
        next = lines.firstIndex(where: { $0.speakable && !playedIDs.contains($0.id) && $0.end > anchor + 0.25 && $0.start > anchor - 2.5 && $0.id != curID }) ?? lines.count
        updateReadyCount()
        pumpPrefetch(at: anchor)
    }

    func setLines(_ new: [DubLine]) {
        cancelPreciseStart()
        silence()
        current = nil
        if isSpeakingNow { isSpeakingNow = false }
        let sorted = new.sorted { $0.start < $1.start }
        lines = sorted
        lineByID = Dictionary(uniqueKeysWithValues: sorted.map { ($0.id, $0) })
        playedIDs.removeAll()
        cache.removeAll()
        cancelPrefetch()
        gateWaitStartedAt = nil
        gatingLineID = nil
        firstUnheardLineWallTime = 0
        unheardLinesCount = 0
        if new.isEmpty {
            resetLagStats()
        }
        let anchor = max(lastTime, 0)
        if anchor > 0.5 {
            for l in lines where l.speakable && (l.end < anchor + 0.05 || (anchor - l.start > 1.0 && anchor - l.start > 0.5 * (l.end - l.start))) {
                playedIDs.insert(l.id)
            }
        }
        resync(at: anchor)
        updateReadyCount()
        if !lines.isEmpty {
            pumpPrefetch(at: anchor)
        }
    }

    func append(_ more: [DubLine]) {
        guard !more.isEmpty else { return }
        lines.append(contentsOf: more)
        lines.sort { $0.start < $1.start }
        for l in more { lineByID[l.id] = l }
        let anchor = max(lastTime, 0)
        resync(at: anchor, keepSpeaking: true)
        evictCache(around: anchor, force: true)
        pumpPrefetch(at: anchor)
    }

    /// Realigns queue immediately on user seek/scrub and cancels stale background synthesis.
    func seek(to rawT: Double) {
        let clampedRaw = max(0, rawT)
        let clamped = shiftedTime(clampedRaw)
        lastRawTime = clampedRaw
        lastTime = clamped
        lastTickWallTime = CFAbsoluteTimeGetCurrent()
        gateWaitStartedAt = nil
        gatingLineID = nil
        cancelPreciseStart()
        silence()
        current = nil
        isSpeakingNow = false
        if slowed || slowFactor < 1 { resetSlow() }
        playback?.setOriginalLevel(1)

        // Cancel in-flight synthesis if it is behind the new playhead or outside lookahead.
        if let flightID = inFlightID,
           let flightLine = lines.first(where: { $0.id == flightID }),
           (flightLine.end < clamped + 0.05 || flightLine.start > clamped + Self.lookaheadWindow) {
            cancelPrefetch()
        } else if inFlightID != nil, !inFlightUrgent {
            // Preempt distant non-urgent work so the line right at the seek target synthesizes first.
            cancelPrefetch()
        }

        // Recompute played set around the new position (same rule as scheduler.js _seek)
        playedIDs.removeAll()
        for l in lines where l.speakable {
            if l.end < clamped + 0.05 || (clamped - l.start > 1.0 && clamped - l.start > 0.5 * (l.end - l.start)) {
                playedIDs.insert(l.id)
            }
        }
        resync(at: clamped)
        updateDisplayOnlyCaption(at: clamped)
        evictCache(around: clamped)
        pumpPrefetch(at: clamped)
    }

    func stop() {
        cancelPrefetch()
        cancelPreciseStart()
        silence()
        current = nil
        isSpeakingNow = false
        gateWaitStartedAt = nil
        gatingLineID = nil
        if slowed || slowFactor < 1 { resetSlow() }
        playback?.setOriginalLevel(1)
    }

    func shutdown() {
        stop()
        cache.removeAll()
        playedIDs.removeAll()
        updateReadyCount()
        pcm.shutdown()
    }

    private func handleSettingsChange(resetVoiceMetrics: Bool) {
        // Drop cached audio synthesized with old voice or speed, keeping the timeline intact (like scheduler.js resynth()).
        cancelPrefetch()
        cache.removeAll()
        if resetVoiceMetrics {
            learnedCharsPerSec = nil
            secPerChar = nil
        }
        gateWaitStartedAt = nil
        gatingLineID = nil
        updateReadyCount()
        if !lines.isEmpty {
            pumpPrefetch(at: max(lastTime, 0))
        }
    }

    private func handleTimingOffsetChange() {
        guard lastRawTime >= 0 else { return }
        let eff = shiftedTime(lastRawTime)
        lastTime = eff
        // Recompute unplayed lines cleanly without discarding pre-synthesized audio cache!
        playedIDs.removeAll()
        for l in lines where l.speakable {
            if l.id == current?.id && isSpeakingNow {
                playedIDs.insert(l.id)
            } else if l.end < eff + 0.05 || (eff - l.start > 1.0 && eff - l.start > 0.5 * (l.end - l.start)) {
                playedIDs.insert(l.id)
            }
        }
        resync(at: eff, keepSpeaking: isSpeakingNow)
        if !isSpeakingNow {
            updateDisplayOnlyCaption(at: eff)
        }
        pumpPrefetch(at: eff)
    }

    private func resetLagStats() {
        lagSamples.removeAll()
        avgLagSeconds = 0
        lastLagDeltaSeconds = 0
        spokenLineCount = 0
        prefetchedReadyCount = 0
    }

    // MARK: - Playback Gate Query

    /// Returns the first unplayed speakable line within `[effT - 2.0, effT + window]`, if any.
    func firstUpcomingLine(at rawT: Double, within window: Double = lookaheadWindow) -> DubLine? {
        let t = shiftedTime(rawT)
        return lines.first { l in
            l.speakable
                && !playedIDs.contains(l.id)
                && l.end > t + 0.2
                && l.start > t - 2.5
                && l.start <= t + window
        }
    }

    /// True once the first upcoming line's neural audio is cached and ready to play immediately
    /// (or when no neural synthesis is needed, e.g. system voice, silent stretch, or timeout).
    func isFirstUpcomingLineReady(at rawT: Double, within window: Double = 32.0) -> Bool {
        let clamped = shiftedTime(max(0, rawT))
        if lastTime < 0 {
            lastRawTime = max(0, rawT)
            lastTime = clamped
        }
        evictCache(around: clamped)

        guard let upcoming = firstUpcomingLine(at: rawT, within: window) else {
            gateWaitStartedAt = nil
            gatingLineID = nil
            pumpPrefetch(at: clamped)
            return true
        }

        switch chooseVoice(for: upcoming) {
        case .system:
            gateWaitStartedAt = nil
            gatingLineID = nil
            return true
        case .pack(let pack, _):
            guard pack.usable else {
                gateWaitStartedAt = nil
                gatingLineID = nil
                return true
            }
            if let entry = cache[upcoming.id] {
                switch entry {
                case .ready(let c) where c.settingsKey == currentSettingsKey:
                    gateWaitStartedAt = nil
                    gatingLineID = nil
                    return true
                case .failed:
                    gateWaitStartedAt = nil
                    gatingLineID = nil
                    return true
                default:
                    break
                }
            }
            let now = CFAbsoluteTimeGetCurrent()
            if gatingLineID != upcoming.id || gateWaitStartedAt == nil {
                gatingLineID = upcoming.id
                gateWaitStartedAt = now
            }
            if let flight = inFlightID, flight != upcoming.id, !inFlightUrgent {
                cancelPrefetch()
            }
            pumpPrefetch(at: clamped, forceUrgentID: upcoming.id)
            if let started = gateWaitStartedAt, now - started > 12.0 {
                return true
            }
            return false
        }
    }

    // MARK: - Clock & Tick

    private func setRate(_ r: Float) {
        guard abs(r - lastRate) > 0.001 else { return }
        lastRate = r
        playback?.setRate(r)
    }

    private func silence() {
        speakToken += 1
        speakTask?.cancel()
        speakTask = nil
        restoreWork?.cancel()
        restoreWork = nil
        busy = false
        isSpeakingNow = false
        pendingSystemLine = nil
        activeUtteranceID = nil
        pausedByVideo = false
        synth.stopSpeaking(at: .immediate)
        pcm.stop()
    }

    private func resync(at t: Double, keepSpeaking: Bool = false) {
        if !keepSpeaking { silence(); current = nil }
        next = lines.firstIndex(where: { $0.speakable && !playedIDs.contains($0.id) && $0.end > t + 0.25 && $0.start > t - 2.5 }) ?? lines.count
        if keepSpeaking, let cur = current, isSpeakingNow, let i = lines.firstIndex(where: { $0.id == cur.id }) {
            next = max(next, i + 1)
        }
    }

    private func updateDisplayOnlyCaption(at t: Double) {
        guard !speaking else { return }
        if let tagLine = lines.first(where: { !$0.speakable && $0.start <= t + 0.05 && $0.end >= t }) {
            if current?.id != tagLine.id {
                current = tagLine
            }
        } else if let cur = current, !cur.speakable {
            current = nil
        }
    }

    /// Call ~10× a second with the video time. Prefetch continues even while `playing == false`.
    func tick(time rawT: Double, playing: Bool) {
        let nowWall = CFAbsoluteTimeGetCurrent()
        // Detect seek jump using raw video clock even when paused
        if lastRawTime >= 0 && (rawT < lastRawTime - 0.6 || rawT > lastRawTime + 2.5) {
            seek(to: rawT)
            lastPlayingState = playing
            return
        }

        let t = shiftedTime(rawT)
        lastRawTime = rawT
        lastTime = t
        lastTickWallTime = nowWall
        lastPlayingState = playing

        // Keep prefetch & cache bounded even while paused/gating so audio is ready before play resumes
        evictCache(around: t)
        pumpPrefetch(at: t)

        if !playing {
            cancelPreciseStart()
            if synth.isSpeaking && !synth.isPaused { synth.pauseSpeaking(at: .word); pausedByVideo = true }
            if pcm.isPlaying && !pcm.isPaused { pcm.pause(); pausedByVideo = true; voicePausedAt = CFAbsoluteTimeGetCurrent() }
            updateDisplayOnlyCaption(at: t)
            return
        }
        if pausedByVideo {
            if synth.isPaused { synth.continueSpeaking() }
            pcm.resume()
            if voicePausedAt > 0 { voicePausedTotal += CFAbsoluteTimeGetCurrent() - voicePausedAt; voicePausedAt = 0 }
            pausedByVideo = false
            reassertDuckNow()
        }

        // Re-assert original-audio ducking every ~1 s while dubbing so WebKit/YouTube never resets mute/volume
        if speaking && nowWall - lastDuckAssertWallTime >= 1.0 {
            lastDuckAssertWallTime = nowWall
            playback?.setOriginalLevel(originalLevel)
        }

        // Self-check: if captions advance while playing, or speech is active, but no audio buffer was
        // scheduled for > 3 s, recover AVAudioEngine & session automatically!
        if firstUnheardLineWallTime > 0 && nowWall - firstUnheardLineWallTime > 3.0 &&
            (lastAudioScheduledWallTime < firstUnheardLineWallTime) {
            triggerSelfRecovery(reason: "captions advancing with no audio buffer scheduled for >3s")
            return
        }
        if busy && !pcm.isPlaying && !synth.isSpeaking && speakTask == nil && nowWall - lastAudioScheduledWallTime > 3.0 {
            triggerSelfRecovery(reason: "busy flag stuck with idle audio engine for >3s")
            return
        }

        // Skip non-speakable lines and lines whose window has already passed while not speaking
        while next < lines.count && !speaking {
            let cand = lines[next]
            if !cand.speakable || playedIDs.contains(cand.id) || cand.end < t - 0.35 || t > deadline(for: cand) {
                if cand.speakable {
                    playedIDs.insert(cand.id)
                    cache.removeValue(forKey: cand.id)
                }
                next += 1
            } else {
                break
            }
        }
        updateReadyCount()

        let teNow = estimatedVideoTimeNow()
        if next < lines.count && lines[next].speakable && lines[next].start <= teNow + triggerLead(for: lines[next]) {
            if !speaking {
                let line = lines[next]
                cancelPreciseStart()
                next += 1
                speak(line, at: t)
            }
        } else if !speaking {
            updateDisplayOnlyCaption(at: t)
            armPreciseStart(at: t)
        }

        adaptVideoRate(at: t)
    }

    // MARK: - Video slow-down (Windows `_adapt`)

    private func resetSlow() {
        slowFactor = 1
        slowed = false
        okSinceWall = 0
        rateChangedWall = CFAbsoluteTimeGetCurrent()
        setRate(1)
    }

    private func applySlowFactor(_ f: Double) {
        let v = (max(0.5, min(1, f)) * 100).rounded() / 100
        guard abs(v - slowFactor) > 0.001 else { return }
        slowFactor = v
        slowed = v < 1
        rateChangedWall = CFAbsoluteTimeGetCurrent()
        setRate(Float(v))
    }

    /// Seconds of the current line's voice still to be heard.
    private func voiceRemaining(for line: DubLine?) -> Double {
        let now = CFAbsoluteTimeGetCurrent()
        if pcm.isPlaying, voiceStartWall > 0 {
            var el = now - voiceStartWall - voicePausedTotal
            if voicePausedAt > 0 { el -= now - voicePausedAt }
            return max(0, voiceDur - el)
        }
        if synth.isSpeaking, let line = line, voiceStartWall > 0 {
            // system voice: estimate from the text length
            let cps = learnedCharsPerSec ?? language.charsPerSecond
            let est = Double(line.text.count) / max(3.0, cps)
            return max(0, est - (now - voiceStartWall - voicePausedTotal))
        }
        return 0
    }

    private func adaptVideoRate(at t: Double) {
        guard autoSlow else {
            if slowFactor < 1 { resetSlow() }
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        var nextLine: DubLine?
        var i = next
        while i < lines.count {
            let c = lines[i]
            if c.speakable && !playedIDs.contains(c.id) { nextLine = c; break }
            i += 1
        }
        let vr = Double(max(0.25, userSpeed))
        var target = 1.0
        if speaking, let nl = nextLine {
            let left = voiceRemaining(for: current)
            if left > 0.25 {
                target = (nl.start - t) / (left * vr)   // the speed at which voice and video end together
            }
        } else if !speaking, let nl = nextLine, cache[nl.id] != nil, !isReadyPCM(nl),
                  t > nl.start - 0.1, t < deadline(for: nl) {
            target = Self.minSlowFactor                 // the next line's voice is still being made
        }
        target = max(Self.minSlowFactor, min(1, target))
        if rateChangedWall > 0 && now - rateChangedWall < 0.25 { return }
        if target < slowFactor - 0.01 {
            okSinceWall = 0
            applySlowFactor(max(target, slowFactor - 0.05))          // ease down
        } else if target > slowFactor + 0.04 || (target >= 1 && slowFactor < 1) {
            if okSinceWall == 0 { okSinceWall = now }
            // ease back up only once the voice has been comfortably in time for a moment
            if now - okSinceWall > 1.5 { applySlowFactor(min(target, slowFactor + 0.03)) }
        } else {
            okSinceWall = 0
        }
    }

    private func cancelPreciseStart() {
        preciseWork?.cancel()
        preciseWork = nil
        preciseLineID = nil
    }

    /// Time from scheduling a buffer until it is heard (speaker ≈ 10–40 ms, Bluetooth ≈ 150–250 ms).
    private func outputLatency() -> Double {
        let s = AVAudioSession.sharedInstance()
        let lat = s.outputLatency + s.ioBufferDuration
        return min(0.45, max(0.0, lat.isFinite ? lat : 0.02))
    }

    private func isReadyPCM(_ line: DubLine) -> Bool {
        if case .ready(let c) = cache[line.id], c.settingsKey == currentSettingsKey { return true }
        return false
    }

    /// How early (video seconds) a line must be triggered so its first syllable is heard at line.start.
    private func triggerLead(for line: DubLine) -> Double {
        if isReadyPCM(line) {
            return outputLatency() + 0.015
        }
        // System voice / not-yet-synthesized: keep the older, earlier lead (synthesis start-up time)
        return Self.speakLead + outputLatency()
    }

    /// Arms a one-shot timer for the next line if it is due before the next tick.
    private func armPreciseStart(at t: Double) {
        guard !speaking, next < lines.count else { return }
        let line = lines[next]
        guard line.speakable, !playedIDs.contains(line.id), isReadyPCM(line) else { return }
        if preciseLineID == line.id { return }
        let effRate = Double(lastRate * max(0.25, userSpeed))
        let te = estimatedVideoTimeNow()
        let dueVideo = line.start - triggerLead(for: line)
        let delayWall = (dueVideo - te) / max(0.25, effRate)
        guard delayWall > 0.004, delayWall < 0.45 else { return }
        cancelPreciseStart()
        preciseLineID = line.id
        let token = speakToken
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.preciseLineID == line.id, token == self.speakToken else { return }
                self.preciseWork = nil
                self.preciseLineID = nil
                guard self.lastPlayingState, !self.speaking, self.next < self.lines.count,
                      self.lines[self.next].id == line.id, !self.playedIDs.contains(line.id) else { return }
                self.next += 1
                self.speak(line, at: self.estimatedVideoTimeNow())
            }
        }
        preciseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delayWall, execute: work)
    }

    /// Removes leading silence (TTS models add 50–150 ms) so speech starts the moment the buffer plays,
    /// and trims trailing silence so the next line is never blocked by a silent tail.
    nonisolated static func trimSilence(_ samples: [Float], sampleRate: Int) -> [Float] {
        guard samples.count > 64, sampleRate > 0 else { return samples }
        let threshold: Float = 0.012
        let pad = max(1, sampleRate / 100)          // keep 10 ms before the first sound
        let tailPad = max(1, sampleRate * 6 / 100)  // keep 60 ms after the last sound
        var first = 0
        while first < samples.count && abs(samples[first]) < threshold { first += 1 }
        if first >= samples.count { return samples }
        var last = samples.count - 1
        while last > first && abs(samples[last]) < threshold { last -= 1 }
        let lo = max(0, first - pad)
        let hi = min(samples.count - 1, last + tailPad)
        if lo == 0 && hi == samples.count - 1 { return samples }
        return Array(samples[lo...hi])
    }

    private func deadline(for line: DubLine) -> Double {
        max(line.end + 0.85, line.start + Self.maxLateTol)
    }

    private func estimatedVideoTimeNow() -> Double {
        guard lastTime >= 0 else { return 0 }
        guard lastPlayingState, lastTickWallTime > 0 else { return lastTime }
        let dt = min(0.5, max(0, CFAbsoluteTimeGetCurrent() - lastTickWallTime))
        let effRate = Double(lastRate * max(0.25, userSpeed))
        return lastTime + dt * effRate
    }

    private func recordAudioStartLag(for line: DubLine) {
        let actualVideoT = estimatedVideoTimeNow()
        let delta = actualVideoT - line.start
        let lag = max(0, delta)
        lastLagDeltaSeconds = delta
        lagSamples.append(lag)
        if lagSamples.count > 30 { lagSamples.removeFirst(lagSamples.count - 30) }
        avgLagSeconds = lagSamples.reduce(0, +) / Double(lagSamples.count)
        spokenLineCount += 1
    }

    // MARK: - Background Pre-Synthesis Queue (40 s Lookahead + Urgency)

    private func cancelPrefetch() {
        synthGen += 1
        prefetchTask?.cancel()
        prefetchTask = nil
        inFlightID = nil
        inFlightUrgent = false
    }

    private func evictCache(around t: Double, force: Bool = false) {
        guard !cache.isEmpty else { return }
        let now = CFAbsoluteTimeGetCurrent()
        if !force && now - lastEvictWallTime < 1.0 { return }
        lastEvictWallTime = now
        var changed = false
        for id in Array(cache.keys) {
            if current?.id == id && isSpeakingNow { continue }
            guard let line = lineByID[id] else {
                cache.removeValue(forKey: id)
                changed = true
                continue
            }
            if playedIDs.contains(id) || line.end < t - 1.0 || line.start > t + Self.lookaheadWindow + 6.0 {
                cache.removeValue(forKey: id)
                changed = true
            }
        }
        if changed { updateReadyCount() }
    }

    private func updateReadyCount() {
        let key = currentSettingsKey
        let count = cache.values.reduce(into: 0) { acc, entry in
            if case .ready(let c) = entry, c.settingsKey == key, !playedIDs.contains(c.lineID) {
                acc += 1
            }
        }
        if prefetchedReadyCount != count {
            prefetchedReadyCount = count
        }
    }

    /// Computes each line's speed factor at prefetch time from the gap to the next speakable line.
    private func computeSpeedFactor(for line: DubLine) -> Double {
        let following = lines.first(where: { $0.speakable && $0.start > line.start + 0.05 })
        let until = following.map(\.start) ?? (line.end + 0.8)
        let rawSlot = max(0.8, until - line.start)
        let scaledSlot = max(0.65, rawSlot / Double(max(0.5, userSpeed)))
        let cps = learnedCharsPerSec ?? language.charsPerSecond
        let estimate = Double(line.text.count) / max(3.0, cps)
        // Speak at most 15 % faster (like VaaniDub for Windows): faster TTS slurs and drops words.
        // Anything beyond that is absorbed by gently slowing the video (adaptVideoRate).
        return min(Self.maxSynthSpeed, max(1.0, estimate / (scaledSlot * 0.95)))
    }

    private func isLineUrgent(_ line: DubLine, at t: Double, forceUrgentID: Int? = nil) -> Bool {
        if forceUrgentID == line.id || gatingLineID == line.id { return true }
        let lead = line.start - t
        if let spc = secPerChar {
            let rateScale = Double(max(0.75, userSpeed))
            return lead < Double(max(1, line.text.count)) * spc * rateScale * 1.2
        }
        return lead < 3.0
    }

    private func pumpPrefetch(at t: Double, forceUrgentID: Int? = nil) {
        let settingsKey = currentSettingsKey

        // Check if an urgent line arrived while a non-urgent far-ahead line is currently synthesizing
        if inFlightID != nil && !inFlightUrgent {
            let hasUrgentWaiting = lines.contains { x in
                guard x.speakable, !playedIDs.contains(x.id), x.id != inFlightID, x.id != current?.id,
                      x.end > t - 0.2, x.start < t + Self.lookaheadWindow,
                      isLineUrgent(x, at: t, forceUrgentID: forceUrgentID) else { return false }
                if case .ready(let c) = cache[x.id], c.settingsKey == settingsKey { return false }
                if case .failed = cache[x.id] { return false }
                if case .pack(let p, _) = chooseVoice(for: x) { return p.usable }
                return false
            }
            if hasUrgentWaiting {
                cancelPrefetch()
            }
        }

        guard inFlightID == nil else { return }

        // Gather uncached neural-voice lines inside the 40 s lookahead window
        var chosen: (line: DubLine, pack: VoicePack, sid: Int, urgent: Bool)?
        for x in lines {
            if !x.speakable { continue }
            if playedIDs.contains(x.id) || (x.id == current?.id && isSpeakingNow) { continue }
            if x.end <= t - 0.25 { continue }
            if x.start >= t + Self.lookaheadWindow { break }

            if let existing = cache[x.id] {
                switch existing {
                case .ready(let c) where c.settingsKey == settingsKey:
                    continue
                case .failed:
                    continue
                default:
                    break
                }
            }

            guard case .pack(let pack, let sid) = chooseVoice(for: x), pack.usable else { continue }

            let gatingThis = (gatingLineID == x.id || forceUrgentID == x.id)
            if lastPlayingState, !gatingThis, let spc = secPerChar {
                let rateScale = Double(max(0.75, userSpeed))
                let readyAt = t + Double(max(1, x.text.count)) * spc * rateScale
                if readyAt > deadline(for: x) - 0.25 {
                    continue
                }
            }

            let urgent = isLineUrgent(x, at: t, forceUrgentID: forceUrgentID)
            if urgent {
                chosen = (x, pack, sid, true)
                break
            }
            if chosen == nil {
                chosen = (x, pack, sid, false)
            }
        }

        guard let job = chosen else { return }

        let factor = computeSpeedFactor(for: job.line)
        let gen = synthGen
        inFlightID = job.line.id
        inFlightUrgent = job.urgent

        prefetchTask = Task { @MainActor [weak self] in
            let res = await job.pack.synthesizeWithMetrics(
                job.line.text,
                sid: job.sid,
                speed: Float(factor),
                urgent: job.urgent,
                lang: language.rawValue
            )
            guard let self, gen == self.synthGen, !Task.isCancelled else { return }
            self.inFlightID = nil
            self.inFlightUrgent = false
            self.prefetchTask = nil

            if let res {
                let charCount = max(1, job.line.text.count)
                let spc = res.computeSeconds / Double(charCount)
                self.secPerChar = self.secPerChar.map { $0 * 0.6 + spc * 0.4 } ?? spc

                let dur = res.sampleRate > 0 ? Double(res.samples.count) / Double(res.sampleRate) : 0
                if dur > 0.05 && factor > 0 {
                    let cps = (Double(charCount) / dur) / factor
                    self.learnedCharsPerSec = self.learnedCharsPerSec.map { $0 * 0.7 + cps * 0.3 } ?? cps
                }

                self.pcm.prepare(sampleRate: res.sampleRate)

                let cached = CachedAudio(
                    lineID: job.line.id,
                    samples: res.samples,
                    sampleRate: res.sampleRate,
                    factor: factor,
                    settingsKey: settingsKey
                )
                self.cache[job.line.id] = .ready(cached)
            } else {
                self.cache[job.line.id] = .failed
            }

            self.updateReadyCount()
            self.evictCache(around: max(self.lastTime, 0))
            self.pumpPrefetch(at: max(self.lastTime, 0))
        }
    }

    // MARK: - Speaking

    private enum Voice {
        case pack(VoicePack, Int)
        case system(AVSpeechSynthesisVoice?, Float)
    }

    private func speak(_ line: DubLine, at t: Double) {
        guard line.speakable else { return }
        playedIDs.insert(line.id)
        let factor = computeSpeedFactor(for: line)
        speakTask?.cancel()
        speakTask = nil
        current = line
        busy = true
        isSpeakingNow = true
        speakToken += 1
        let token = speakToken

        switch chooseVoice(for: line) {
        case .pack(let pack, let sid):
            // 1. Fast path: pre-synthesized PCM is already cached -> play immediately!
            if case .ready(let cached) = cache[line.id], cached.settingsKey == currentSettingsKey {
                cache.removeValue(forKey: line.id)
                updateReadyCount()
                playPCMBuffer(samples: cached.samples, sampleRate: cached.sampleRate, line: line, token: token)
                pumpPrefetch(at: t)
                return
            }

            // 2. If this exact line failed neural synthesis earlier, fall back immediately to system voice.
            if case .failed = cache[line.id] {
                cache.removeValue(forKey: line.id)
                speakSystem(line: line, voice: systemVoices().first, pitch: 1, factor: factor)
                pumpPrefetch(at: t)
                return
            }

            // 3. Cache miss (e.g. brand-new live cue with zero lead): wait on in-flight task if matching,
            //    otherwise synthesize urgently right now.
            speakTask = Task { @MainActor [weak self] in
                guard let self else { return }
                var readySamples: (samples: [Float], sampleRate: Int)?

                if self.inFlightID == line.id, let task = self.prefetchTask {
                    await task.value
                    guard token == self.speakToken, !Task.isCancelled else { return }
                    if case .ready(let cached) = self.cache[line.id] {
                        self.cache.removeValue(forKey: line.id)
                        self.updateReadyCount()
                        readySamples = (cached.samples, cached.sampleRate)
                    }
                } else {
                    if self.inFlightID != nil { self.cancelPrefetch() }
                    if let res = await pack.synthesizeWithMetrics(line.text, sid: sid, speed: Float(factor), urgent: true, lang: language.rawValue) {
                        let charCount = max(1, line.text.count)
                        let spc = res.computeSeconds / Double(charCount)
                        self.secPerChar = self.secPerChar.map { $0 * 0.6 + spc * 0.4 } ?? spc
                        readySamples = (res.samples, res.sampleRate)
                    }
                }

                guard token == self.speakToken, !Task.isCancelled else { return }
                self.speakTask = nil

                // Drop if the video already ran far past this line while synthesizing
                let nowT = self.estimatedVideoTimeNow()
                if nowT > self.deadline(for: line) + 0.6 && self.next < self.lines.count && nowT >= self.lines[self.next].start {
                    self.busy = false
                    self.isSpeakingNow = false
                    self.current = nil
                    self.pumpPrefetch(at: nowT)
                    return
                }

                guard let audio = readySamples else {
                    self.speakSystem(line: line, voice: self.systemVoices().first, pitch: 1, factor: factor)
                    self.pumpPrefetch(at: nowT)
                    return
                }
                self.playPCMBuffer(samples: audio.samples, sampleRate: audio.sampleRate, line: line, token: token)
                self.pumpPrefetch(at: nowT)
            }

        case .system(let voice, let pitch):
            speakSystem(line: line, voice: voice, pitch: pitch, factor: factor)
        }
    }

    private func playPCMBuffer(samples: [Float], sampleRate: Int, line: DubLine, token: Int) {
        let trimmed = Self.trimSilence(samples, sampleRate: sampleRate)
        let scheduled = pcm.play(trimmed, sampleRate: sampleRate) { [weak self] in
            guard let self, token == self.speakToken else { return }
            self.finished()
        }
        if scheduled {
            voiceDur = sampleRate > 0 ? Double(trimmed.count) / Double(sampleRate) : 0
            voiceStartWall = CFAbsoluteTimeGetCurrent()
            voicePausedTotal = 0
            voicePausedAt = 0
            recordAudioStartLag(for: line)
            started()
            if pausedByVideo { pcm.pause(); voicePausedAt = CFAbsoluteTimeGetCurrent() }
        } else {
            unheardLinesCount += 1
            if firstUnheardLineWallTime == 0 {
                firstUnheardLineWallTime = CFAbsoluteTimeGetCurrent()
            }
        }
    }

    private func speakSystem(line: DubLine, voice: AVSpeechSynthesisVoice?, pitch: Float, factor: Double) {
        try? AVAudioSessionHelper.activate()
        let spoken = HindiTTSText.hasDevanagari(line.text) ? HindiTTSText.clean(line.text) : line.text
        let u = AVSpeechUtterance(string: spoken.isEmpty ? line.text : spoken)
        u.voice = voice ?? AVSpeechSynthesisVoice(language: language.ttsCode)
        u.pitchMultiplier = pitch
        u.rate = min(AVSpeechUtteranceMaximumSpeechRate * 0.66, AVSpeechUtteranceDefaultSpeechRate * Float(factor))
        u.preUtteranceDelay = 0
        u.postUtteranceDelay = 0
        pendingSystemLine = line
        activeUtteranceID = ObjectIdentifier(u)
        busy = true
        if !isSpeakingNow { isSpeakingNow = true }
        if firstUnheardLineWallTime == 0 {
            firstUnheardLineWallTime = CFAbsoluteTimeGetCurrent()
        }
        voiceStartWall = CFAbsoluteTimeGetCurrent(); voicePausedTotal = 0; voicePausedAt = 0
        synth.speak(u)
    }

    private func systemVoices() -> [AVSpeechSynthesisVoice] { VoiceCatalog.voices(for: language) }

    private func chooseVoice(for line: DubLine) -> Voice {
        let all = systemVoices()
        let packsOK = VoiceLibrary.hasVoices(for: language)
        let preferredSystem = preferredVoiceID.flatMap { id in all.first { $0.identifier == id } }

        // a voice the user picked always speaks (in the chosen language); "अपने-आप" lets pitch decide
        if let v = VoiceLibrary.resolve(preferredVoiceID) { return .pack(v.0, v.1) }

        if voiceMode == .perChar, let f0 = line.pitch {
            if packsOK, let v = VoiceLibrary.forPitch(f0, lang: language) { return .pack(v.0, v.1) }
            let male = all.first { $0.gender == .male }
            let female = all.first { $0.gender == .female }
            let fallback = preferredSystem ?? female ?? male ?? all.first
            switch f0 {
            case ..<110: return male.map { .system($0, 0.9) } ?? .system(fallback, 0.72)
            case ..<165: return male.map { .system($0, 1.05) } ?? .system(fallback, 0.85)
            case ..<260: return female.map { .system($0, 1.0) } ?? .system(fallback, 1.3)
            default: return female.map { .system($0, 1.25) } ?? .system(fallback, 1.45)
            }
        }
        if packsOK {
            // the chosen voice speaks the chosen language, whatever language the voice itself is
            if let v = VoiceLibrary.resolve(preferredVoiceID) { return .pack(v.0, v.1) }
            if preferredSystem == nil, let v = VoiceLibrary.defaultVoice(for: language) { return .pack(v.0, v.1) }
        }
        return .system(preferredSystem ?? all.first, 1.0)
    }

    private func started() {
        restoreWork?.cancel()
        restoreWork = nil
        lastAudioScheduledWallTime = CFAbsoluteTimeGetCurrent()
        lastDuckAssertWallTime = lastAudioScheduledWallTime
        firstUnheardLineWallTime = 0
        unheardLinesCount = 0
        playback?.setOriginalLevel(originalLevel)
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        let uid = ObjectIdentifier(u)
        Task { @MainActor [weak self] in
            guard let self, self.activeUtteranceID == uid else { return }
            if let line = self.pendingSystemLine {
                self.pendingSystemLine = nil
                self.recordAudioStartLag(for: line)
            }
            self.started()
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        let uid = ObjectIdentifier(u)
        Task { @MainActor [weak self] in
            guard let self, self.activeUtteranceID == uid else { return }
            self.activeUtteranceID = nil
            self.finished()
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        let uid = ObjectIdentifier(u)
        Task { @MainActor [weak self] in
            guard let self, self.activeUtteranceID == uid else { return }
            self.activeUtteranceID = nil
            self.finished()
        }
    }

    private func finished() {
        busy = false
        isSpeakingNow = false
        pendingSystemLine = nil
        current = nil
        if lastTime >= 0 {
            updateDisplayOnlyCaption(at: lastTime)
        }
        restoreWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.speaking else { return }
            self.playback?.setOriginalLevel(1)
        }
        restoreWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }
}
