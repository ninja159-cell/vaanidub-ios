import AVFoundation
import Foundation

struct DubLine: Identifiable, Equatable {
    let id: Int
    var start: Double
    var end: Double
    var source: String      // what was said (original language)
    var text: String        // what we say (target language)
    var pitch: Double?      // median F0 of the original speaker, Hz (for per-character voices)
}

/// What the engine needs from a player (AVPlayer for files, the YouTube page for YouTube).
@MainActor
protocol DubPlayback: AnyObject {
    func setOriginalLevel(_ level: Float)   // 0…1 volume of the original audio
    func setRate(_ rate: Float)             // playback speed (1 = normal)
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

/// Speaks dub lines in time with a playing video: picks the line for the current time,
/// fits its speed into the gap, lowers the original audio while it talks, and slows the video
/// a little when the dub falls behind.
@MainActor
final class DubEngine: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var lines: [DubLine] = []
    @Published private(set) var current: DubLine?
    @Published private(set) var slowed = false

    weak var playback: DubPlayback?
    var language: DubLanguage = .hi
    var voiceMode: VoiceMode = .narrator
    var originalLevel: Float = 0.25
    var autoSlow = true
    var preferredVoiceID: String?

    private let synth = AVSpeechSynthesizer()
    private var next = 0
    private var lastTime: Double = -1
    private var pausedByVideo = false
    private var restoreWork: DispatchWorkItem?

    override init() {
        super.init()
        synth.delegate = self
    }

    // MARK: lines

    func setLines(_ new: [DubLine]) {
        lines = new.sorted { $0.start < $1.start }
        resync(at: max(lastTime, 0))
    }

    func append(_ more: [DubLine]) {
        guard !more.isEmpty else { return }
        lines.append(contentsOf: more)
        lines.sort { $0.start < $1.start }
        resync(at: max(lastTime, 0), keepSpeaking: true)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        current = nil
        if slowed { playback?.setRate(1); slowed = false }
        playback?.setOriginalLevel(1)
    }

    private func resync(at t: Double, keepSpeaking: Bool = false) {
        if !keepSpeaking { synth.stopSpeaking(at: .immediate) }
        // the first line that still has something left to say at time t
        next = lines.firstIndex(where: { $0.end > t + 0.2 && $0.start > t - 1.0 }) ?? lines.count
        if keepSpeaking, let cur = current, let i = lines.firstIndex(where: { $0.id == cur.id }) {
            next = max(next, i + 1)
        }
    }

    // MARK: clock

    /// Call ~10× a second with the video time.
    func tick(time t: Double, playing: Bool) {
        defer { lastTime = t }
        if !playing {
            if synth.isSpeaking && !synth.isPaused { synth.pauseSpeaking(at: .word); pausedByVideo = true }
            return
        }
        if pausedByVideo { synth.continueSpeaking(); pausedByVideo = false }

        // a jump (seek) of the video
        if lastTime >= 0 && (t < lastTime - 0.6 || t > lastTime + 2.5) {
            stop()
            resync(at: t)
        }

        // lines we can no longer catch (the video ran past them while we were busy)
        while next < lines.count && lines[next].end < t - 0.4 && !synth.isSpeaking { next += 1 }

        if next < lines.count && lines[next].start <= t + 0.1 {
            if !synth.isSpeaking {
                speak(lines[next], at: t)
                next += 1
            } else if autoSlow && t - lines[next].start > 0.6 && !slowed {
                playback?.setRate(0.9)
                slowed = true
            }
        }
        if slowed && (!synth.isSpeaking || next >= lines.count || lines[next].start > t + 0.3) {
            playback?.setRate(1)
            slowed = false
        }
    }

    // MARK: speaking

    private func speak(_ line: DubLine, at t: Double) {
        let following = lines.first(where: { $0.start > line.start + 0.05 })
        let until = following.map { $0.start } ?? (line.end + 0.8)
        let available = max(0.8, until - max(t, line.start))
        let estimate = Double(line.text.count) / language.charsPerSecond
        let factor = min(1.45, max(1.0, estimate / available))

        let u = AVSpeechUtterance(string: line.text)
        let (voice, pitchMul) = chooseVoice(for: line)
        u.voice = voice
        u.pitchMultiplier = pitchMul
        u.rate = min(AVSpeechUtteranceMaximumSpeechRate * 0.66, AVSpeechUtteranceDefaultSpeechRate * Float(factor))
        u.preUtteranceDelay = 0
        u.postUtteranceDelay = 0
        current = line
        synth.speak(u)
    }

    private func chooseVoice(for line: DubLine) -> (AVSpeechSynthesisVoice?, Float) {
        let all = VoiceCatalog.voices(for: language)
        let picked = preferredVoiceID.flatMap { id in all.first { $0.identifier == id } }
        guard voiceMode == .perChar, let f0 = line.pitch else {
            return (picked ?? all.first ?? AVSpeechSynthesisVoice(language: language.ttsCode), 1.0)
        }
        // pitch classes (same thresholds as the desktop app): deep man, young man, woman, girl
        let male = all.first { $0.gender == .male }
        let female = all.first { $0.gender == .female } ?? all.first
        let fallback: AVSpeechSynthesisVoice? = picked ?? female ?? male ?? AVSpeechSynthesisVoice(language: language.ttsCode)
        switch f0 {
        case ..<110:
            if let m = male { return (m, 0.9) }
            return (fallback, 0.72)
        case ..<165:
            if let m = male { return (m, 1.05) }
            return (fallback, 0.85)
        case ..<260:
            if let f = female { return (f, 1.0) }
            return (fallback, 1.3)
        default:
            if let f = female { return (f, 1.25) }
            return (fallback, 1.45)
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        Task { @MainActor in
            self.restoreWork?.cancel()
            self.playback?.setOriginalLevel(self.originalLevel)
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    private func finished() {
        current = nil
        restoreWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.synth.isSpeaking else { return }
            self.playback?.setOriginalLevel(1)
        }
        restoreWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }
}
