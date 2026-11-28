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
/// a little when the dub falls behind. Hindi uses VaaniDub's own voices when the model is
/// installed (a real recorded man as narrator by default), otherwise the iPhone voices.
@MainActor
final class DubEngine: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var lines: [DubLine] = []
    @Published private(set) var current: DubLine?
    @Published private(set) var slowed = false

    // Auto-slow tuning. A gentle slowdown (0.93 rather than 0.9) is a smaller speed step, so the
    // change is far less noticeable; a minimum dwell plus catch-up margin stop the rate from
    // flickering between normal and slow, which is what made the video look like it was stuttering.
    private static let slowRate: Float = 0.93
    private static let behindToSlow = 0.7      // seconds the dub must be behind before easing down
    private static let minSlowDwell = 0.5      // once slowed, stay slowed at least this long
    private static let aheadToRestore = 0.5    // only speed back up once this comfortably caught up
    private var slowedSince: Double = 0
    private var lastRate: Float = 1

    weak var playback: DubPlayback?
    var language: DubLanguage = .hi
    var voiceMode: VoiceMode = .narrator
    var originalLevel: Float = 0.25
    var autoSlow = true
    var preferredVoiceID: String?

    private let synth = AVSpeechSynthesizer()
    private let pcm = PCMPlayer()
    private var busy = false           // true from the start of a line until its audio ends
    private var speakToken = 0
    private var next = 0
    private var lastTime: Double = -1
    private var pausedByVideo = false
    private var restoreWork: DispatchWorkItem?

    override init() {
        super.init()
        synth.delegate = self
    }

    private var speaking: Bool { busy || synth.isSpeaking }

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
        silence()
        current = nil
        if slowed { setRate(1); slowed = false }
        playback?.setOriginalLevel(1)
    }

    /// Change the video speed, but never re-send the same rate — a redundant rate change still
    /// makes AVPlayer and the YouTube player hitch for a frame.
    private func setRate(_ r: Float) {
        guard abs(r - lastRate) > 0.001 else { return }
        lastRate = r
        playback?.setRate(r)
    }

    private func silence() {
        speakToken += 1
        busy = false
        pausedByVideo = false
        synth.stopSpeaking(at: .immediate)
        pcm.stop()
    }

    private func resync(at t: Double, keepSpeaking: Bool = false) {
        if !keepSpeaking { silence(); current = nil }
        // the first line that still has something left to say at time t
        next = lines.firstIndex(where: { $0.end > t + 0.25 && $0.start > t - 2.5 }) ?? lines.count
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
            if pcm.isPlaying && !pcm.isPaused { pcm.pause(); pausedByVideo = true }
            return
        }
        if pausedByVideo {
            if synth.isPaused { synth.continueSpeaking() }
            pcm.resume()
            pausedByVideo = false
        }

        // a jump (seek) of the video
        if lastTime >= 0 && (t < lastTime - 0.6 || t > lastTime + 2.5) {
            stop()
            resync(at: t)
        }

        // lines we can no longer catch (the video ran past them while we were busy)
        while next < lines.count && lines[next].end < t - 0.4 && !speaking { next += 1 }

        if next < lines.count && lines[next].start <= t + 0.1 {
            if !speaking {
                speak(lines[next], at: t)
                next += 1
            } else if autoSlow && t - lines[next].start > DubEngine.behindToSlow && !slowed {
                setRate(DubEngine.slowRate)
                slowed = true
                slowedSince = t
            }
        }
        // Return to normal speed only once the dub has comfortably caught up AND we have held the
        // slow speed for a moment — otherwise the rate toggles every few frames and the picture
        // judders at each switch.
        if slowed {
            let caughtUp = !speaking || next >= lines.count || lines[next].start > t + DubEngine.aheadToRestore
            if caughtUp && t - slowedSince > DubEngine.minSlowDwell {
                setRate(1)
                slowed = false
            }
        }
    }

    // MARK: speaking

    private enum Voice {
        case pack(VoicePack, Int)
        case system(AVSpeechSynthesisVoice?, Float)
    }

    private func speak(_ line: DubLine, at t: Double) {
        let following = lines.first(where: { $0.start > line.start + 0.05 })
        let until = following.map { $0.start } ?? (line.end + 0.8)
        let available = max(0.8, until - max(t, line.start))
        let estimate = Double(line.text.count) / language.charsPerSecond
        let factor = min(1.45, max(1.0, estimate / available))
        current = line
        busy = true
        speakToken += 1
        let token = speakToken

        switch chooseVoice(for: line) {
        case .pack(let pack, let sid):
            Task { @MainActor in
                let audio = await pack.synthesize(line.text, sid: sid, speed: Float(factor))
                guard token == self.speakToken else { return }
                guard let audio else {
                    self.speakSystem(line.text, voice: self.systemVoices().first, pitch: 1, factor: factor)
                    return
                }
                self.started()
                self.pcm.play(audio.samples, sampleRate: audio.sampleRate) { [weak self] in
                    guard let self, token == self.speakToken else { return }
                    self.finished()
                }
                if self.pausedByVideo { self.pcm.pause() }
            }
        case .system(let voice, let pitch):
            speakSystem(line.text, voice: voice, pitch: pitch, factor: factor)
        }
    }

    private func speakSystem(_ text: String, voice: AVSpeechSynthesisVoice?, pitch: Float, factor: Double) {
        let u = AVSpeechUtterance(string: text)
        u.voice = voice ?? AVSpeechSynthesisVoice(language: language.ttsCode)
        u.pitchMultiplier = pitch
        u.rate = min(AVSpeechUtteranceMaximumSpeechRate * 0.66, AVSpeechUtteranceDefaultSpeechRate * Float(factor))
        u.preUtteranceDelay = 0
        u.postUtteranceDelay = 0
        busy = true // cleared in didFinish / didCancel
        synth.speak(u)
    }

    private func systemVoices() -> [AVSpeechSynthesisVoice] { VoiceCatalog.voices(for: language) }

    private func chooseVoice(for line: DubLine) -> Voice {
        let all = systemVoices()
        let packsOK = language == .hi && VoiceLibrary.hasHindiVoices
        let preferredSystem = preferredVoiceID.flatMap { id in all.first { $0.identifier == id } }

        if voiceMode == .perChar, let f0 = line.pitch {
            if packsOK, let v = VoiceLibrary.forPitch(f0) { return .pack(v.0, v.1) }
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
            if let v = VoiceLibrary.resolve(preferredVoiceID) { return .pack(v.0, v.1) }
            if preferredSystem == nil, let v = VoiceLibrary.defaultNarrator { return .pack(v.0, v.1) }
        }
        return .system(preferredSystem ?? all.first, 1.0)
    }

    private func started() {
        restoreWork?.cancel()
        playback?.setOriginalLevel(originalLevel)
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        Task { @MainActor in self.started() }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    private func finished() {
        busy = false
        current = nil
        restoreWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.speaking else { return }
            self.playback?.setOriginalLevel(1)
        }
        restoreWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }
}
