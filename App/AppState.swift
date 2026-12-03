import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum Route: Hashable {
    case local(URL)          // a video file on the phone (mp4/mov via AVPlayer, mkv/avi/ts/flv/wmv/… via VLC)
    case youtube(String)     // YouTube video id
    case web(URL)            // any other web page (in-app browser)
    case download(URL)       // a direct video link: download, then play as local
}

enum AppTab: String, Hashable {
    case home
    case videos
    case web
    case settings
}

enum MediaFormat {
    /// Formats iOS AVFoundation decodes natively and lightly.
    static let nativeExtensions: Set<String> = [
        "mp4", "m4v", "mov", "qt", "3gp", "3g2",
        "m4a", "mp3", "wav", "aac", "caf", "aif", "aiff"
    ]

    /// Additional container/codec formats decoded by MobileVLCKit.
    static let vlcExtensions: Set<String> = [
        "mkv", "mk3d", "avi", "divx", "ts", "mts", "m2ts",
        "flv", "f4v", "wmv", "asf", "webm", "ogv", "ogg",
        "mpg", "mpeg", "mpe", "vob", "rm", "rmvb", "dat",
        "flac", "opus", "wma", "mka"
    ]

    static let allPlayableExtensions: Set<String> = nativeExtensions.union(vlcExtensions)

    static func usesNativeAVPlayer(_ url: URL) -> Bool {
        nativeExtensions.contains(url.pathExtension.lowercased())
    }

    static func isSupportedFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if allPlayableExtensions.contains(ext) { return true }
        if let ut = UTType(filenameExtension: ext),
           ut.conforms(to: .audiovisualContent) || ut.conforms(to: .movie) || ut.conforms(to: .video) || ut.conforms(to: .audio) {
            return true
        }
        return false
    }
}

enum VoiceMode: String, CaseIterable, Identifiable {
    case narrator, perChar
    var id: String { rawValue }
    var title: String { self == .narrator ? "कहानीकार (एक आवाज़)" : "किरदार के हिसाब से" }
}

/// User-selected subtitle source preference (player bar & fullscreen assistant orb).
enum SubtitleSourceChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto
    case textSubtitles
    case screenOCR
    case whisper

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "ऑटो"
        case .textSubtitles: return "ऐप-YouTube सबटाइटल"
        case .screenOCR: return "स्क्रीन पर लिखे सबटाइटल"
        case .whisper: return "आवाज़ से (Whisper)"
        }
    }

    var shortTitle: String {
        switch self {
        case .auto: return "ऑटो"
        case .textSubtitles: return "सबटाइटल"
        case .screenOCR: return "स्क्रीन"
        case .whisper: return "आवाज़"
        }
    }
}

/// The subtitle source currently driving dubbing (shown in the player source badge).
enum ActiveSubtitleSource: String, Equatable, Sendable {
    case none
    case textSubtitles
    case youtubeCC
    case screenOCR
    case whisper

    var badgeText: String {
        switch self {
        case .none: return ""
        case .textSubtitles: return "स्रोत: सबटाइटल"
        case .youtubeCC: return "स्रोत: YouTube CC"
        case .screenOCR: return "स्रोत: स्क्रीन"
        case .whisper: return "स्रोत: आवाज़"
        }
    }

    var shortName: String {
        switch self {
        case .none: return "—"
        case .textSubtitles: return "सबटाइटल"
        case .youtubeCC: return "YouTube CC"
        case .screenOCR: return "स्क्रीन (OCR)"
        case .whisper: return "आवाज़ (Whisper)"
        }
    }
}

/// A selectable text subtitle track (sidecar file, MKV S_TEXT track, AVPlayer legible track, YouTube CC, or web track).
struct SubtitleTrackOption: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let language: String?
    var isImageTrack: Bool = false
}

/// How captions are displayed on screen (controlled from player & fullscreen orb).
enum CaptionDisplayMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case translated
    case original
    case both
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .translated: return "अनुवाद"
        case .original: return "मूल"
        case .both: return "दोनों"
        case .off: return "बंद"
        }
    }
}

/// Language setting for Apple Vision on-screen OCR ("OCR भाषा").
enum OCRLanguageOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto
    case en
    case hi
    case ja
    case zh
    case ko
    case es
    case fr
    case de
    case ru

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "ऑटो (Auto)"
        case .en: return "अंग्रेज़ी (English)"
        case .hi: return "हिंदी (Hindi)"
        case .ja: return "जापानी (日本語)"
        case .zh: return "चीनी (中文)"
        case .ko: return "कोरियाई (한국어)"
        case .es: return "स्पैनिश (Español)"
        case .fr: return "फ्रेंच (Français)"
        case .de: return "जर्मन (Deutsch)"
        case .ru: return "रूसी (Русский)"
        }
    }

    var shortTitle: String {
        switch self {
        case .auto: return "ऑटो"
        case .en: return "EN"
        case .hi: return "हिंदी"
        case .ja: return "日本語"
        case .zh: return "中文"
        case .ko: return "한국어"
        case .es: return "ES"
        case .fr: return "FR"
        case .de: return "DE"
        case .ru: return "RU"
        }
    }

    /// Preferred BCP-47 identifiers for `VNRecognizeTextRequest.recognitionLanguages`.
    func visionLanguages(detected: String? = nil) -> [String] {
        var list: [String]
        switch self {
        case .auto:
            list = ["en-US", "hi-IN"]
            if let d = detected, let mapped = Self.bcp47(for: d), !list.contains(mapped) {
                list.append(mapped)
            }
        case .en: list = ["en-US"]
        case .hi: list = ["hi-IN", "en-US"]
        case .ja: list = ["ja-JP", "en-US"]
        case .zh: list = ["zh-Hans", "zh-Hant", "en-US"]
        case .ko: list = ["ko-KR", "en-US"]
        case .es: list = ["es-ES", "en-US"]
        case .fr: list = ["fr-FR", "en-US"]
        case .de: list = ["de-DE", "en-US"]
        case .ru: list = ["ru-RU", "en-US"]
        }
        return list
    }

    var plausibilityCode: String {
        switch self {
        case .auto: return "auto"
        case .en: return "en"
        default: return rawValue
        }
    }

    static func bcp47(for langCode: String) -> String? {
        let base = LangUtil.base(langCode)
        switch base {
        case "en": return "en-US"
        case "hi": return "hi-IN"
        case "ja": return "ja-JP"
        case "zh": return "zh-Hans"
        case "ko": return "ko-KR"
        case "es": return "es-ES"
        case "fr": return "fr-FR"
        case "de": return "de-DE"
        case "ru": return "ru-RU"
        case "it": return "it-IT"
        case "pt": return "pt-BR"
        case "ar": return "ar-SA"
        case "th": return "th-TH"
        case "vi": return "vi-VN"
        default: return nil
        }
    }
}

/// Whisper models the app can download on first use (from Hugging Face, then offline).
enum WhisperModel: String, CaseIterable, Identifiable {
    case base = "openai_whisper-base"
    case small = "openai_whisper-small_216MB"
    case turbo = "openai_whisper-large-v3-v20240930_turbo_632MB"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .base: return "हल्का (≈150 MB, सबसे तेज़)"
        case .small: return "अच्छा (≈216 MB) – सुझाया गया"
        case .turbo: return "सबसे अच्छा (≈630 MB, धीमा)"
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var path: [Route] = []
    @Published var selectedTab: AppTab = .home
    @Published var libraryVersion: Int = 0
    @Published var banner: String?
    @Published var pendingOpenFilePicker = false
    @Published var pendingDownloadPrompt = false
    @Published var pendingYouTubeChoiceID: String? = nil
    @Published var activeYouTubeDownloadID: String? = nil
    /// True while a tab's own content is fullscreen (web video) — hides the floating tab bar.
    @Published var immersiveTab = false

    func presentYouTubeChoice(_ videoId: String) {
        activeYouTubeDownloadID = nil
        pendingYouTubeChoiceID = videoId
    }

    func presentYouTubeDownload(_ videoId: String) {
        pendingYouTubeChoiceID = nil
        activeYouTubeDownloadID = videoId
    }

    func openYouTubePlayer(_ videoId: String) {
        pendingYouTubeChoiceID = nil
        activeYouTubeDownloadID = nil
        path.append(.youtube(videoId))
    }

    private static let d = UserDefaults.standard
    private var lastHandledIncoming: (path: String, date: Date)?

    @Published var target: DubLanguage = DubLanguage(rawValue: AppState.d.string(forKey: "target") ?? "") ?? .hi {
        didSet { AppState.d.set(target.rawValue, forKey: "target") }
    }
    @Published var model: WhisperModel = WhisperModel(rawValue: AppState.d.string(forKey: "model") ?? "") ?? .small {
        didSet { AppState.d.set(model.rawValue, forKey: "model") }
    }
    @Published var voiceMode: VoiceMode = VoiceMode(rawValue: AppState.d.string(forKey: "voiceMode") ?? "") ?? .narrator {
        didSet { AppState.d.set(voiceMode.rawValue, forKey: "voiceMode") }
    }
    @Published var hinglish: Bool = (AppState.d.object(forKey: "hinglish") as? Bool) ?? true {
        didSet { AppState.d.set(hinglish, forKey: "hinglish") }
    }
    /// Default video speed for every player, picked from the Home "स्पीड" pill (1 → 1.25 → 1.5 → 0.75).
    @Published var videoSpeed: Double = AppState.savedVideoSpeed {
        didSet { AppState.d.set(videoSpeed, forKey: "videoSpeed") }
    }
    nonisolated static var savedVideoSpeed: Double {
        let v = (UserDefaults.standard.object(forKey: "videoSpeed") as? Double) ?? 1.0
        return [0.75, 1.0, 1.25, 1.5].contains(v) ? v : 1.0
    }
    func cycleVideoSpeed() {
        let order: [Double] = [1.0, 1.25, 1.5, 0.75]
        let i = order.firstIndex(of: videoSpeed) ?? 0
        videoSpeed = order[(i + 1) % order.count]
    }
    @Published var origVolume: Double = (AppState.d.object(forKey: "origVolume") as? Double) ?? 0.25 {
        didSet { AppState.d.set(origVolume, forKey: "origVolume") }
    }
    @Published var autoSlow: Bool = (AppState.d.object(forKey: "autoSlow") as? Bool) ?? true {
        didSet { AppState.d.set(autoSlow, forKey: "autoSlow") }
    }
    @Published var ytMuteWhileSpeaking: Bool = (AppState.d.object(forKey: "ytMute") as? Bool) ?? true {
        didSet { AppState.d.set(ytMuteWhileSpeaking, forKey: "ytMute") }
    }
    /// Debug toggle ("डब लैग दिखाओ") overlaying average line.start vs actual audio start lag.
    @Published var showDubLag: Bool = (AppState.d.object(forKey: "showDubLag") as? Bool) ?? false {
        didSet { AppState.d.set(showDubLag, forKey: "showDubLag") }
    }
    /// Chosen voice. The language (what is said) and the voice (who says it) are separate: an
    /// offline voice ("pack:…") is ONE choice for every language — a Hindi dub can be spoken by an
    /// English voice and the other way round. iPhone voices stay per language ("" = automatic).
    @Published var voiceIDs: VoiceChoices = VoiceChoices(
        perLanguage: (AppState.d.dictionary(forKey: "voiceIDs") as? [String: String]) ?? [:],
        audio: AppState.d.string(forKey: "audioVoiceID") ?? "") {
        didSet {
            AppState.d.set(voiceIDs.perLanguage, forKey: "voiceIDs")
            AppState.d.set(voiceIDs.audio, forKey: "audioVoiceID")
        }
    }
    /// On-screen OCR language setting ("OCR भाषा")
    @Published var ocrLanguage: OCRLanguageOption = OCRLanguageOption(rawValue: AppState.d.string(forKey: "ocrLanguage") ?? "") ?? .auto {
        didSet { AppState.d.set(ocrLanguage.rawValue, forKey: "ocrLanguage") }
    }
    /// Caption overlay mode across all players (अनुवाद / मूल / दोनों / बंद)
    @Published var captionMode: CaptionDisplayMode = CaptionDisplayMode(rawValue: AppState.d.string(forKey: "captionMode") ?? "") ?? .translated {
        didSet { AppState.d.set(captionMode.rawValue, forKey: "captionMode") }
    }
    /// Dub timing offset in seconds (-1.0 ... +1.0)
    @Published var dubOffset: Double = {
        let v = (AppState.d.object(forKey: "dubOffset") as? Double) ?? 0.0
        return max(-1.0, min(1.0, v))
    }() {
        didSet {
            let clamped = max(-1.0, min(1.0, (dubOffset * 10.0).rounded() / 10.0))
            AppState.d.set(clamped, forKey: "dubOffset")
        }
    }

    // MARK: - Opening things

    static let playableExtensions: Set<String> = MediaFormat.allPlayableExtensions

    /// Entry point for anything arriving from outside: "Open in / Copy to VaaniDub", Files, AirDrop,
    /// Telegram share, or a `vaanidub://` URL.
    func handleIncoming(_ url: URL) {
        let key = url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
        if let prev = lastHandledIncoming, prev.path == key, Date().timeIntervalSince(prev.date) < 1.2 {
            return
        }
        lastHandledIncoming = (key, Date())

        if url.scheme == "vaanidub" {
            if let link = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value {
                open(link: link)
            }
            drainSharedInbox()
        } else {
            open(url: url)
        }
    }

    /// Imports any waiting files from the shared inbox or `Documents/Inbox` (e.g. "Copy to VaaniDub").
    func drainSharedInbox() {
        var files = SharedBox.drain()
        let docsInbox = VideoLibrary.documentsRoot.appendingPathComponent("Inbox", isDirectory: true)
        let inboxItems = ((try? FileManager.default.contentsOfDirectory(at: docsInbox, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
        files.append(contentsOf: inboxItems)

        guard !files.isEmpty else { return }
        var firstPlayable: URL?
        var skipped: [String] = []
        for f in files {
            if MediaFormat.isSupportedFile(f) {
                if let local = try? VideoLibrary.importFile(f, source: .shared) {
                    firstPlayable = firstPlayable ?? local
                }
            } else {
                skipped.append(f.pathExtension.uppercased())
            }
            try? FileManager.default.removeItem(at: f)
        }
        libraryVersion += 1
        if let local = firstPlayable {
            selectedTab = .videos
            path = [.local(local)]
        } else if let ext = skipped.first, !ext.isEmpty {
            banner = "यह फाइल (.\(ext.lowercased())) वीडियो या ऑडियो नहीं लगती।"
        }
    }

    /// Called for files shared/opened from other apps (Telegram, Files, …) and for links.
    func open(url: URL, source: VideoLibrary.ImportSource = .shared) {
        if url.isFileURL {
            guard MediaFormat.isSupportedFile(url) else {
                banner = "यह फाइल (.\(url.pathExtension.lowercased())) वीडियो या ऑडियो फॉर्मैट नहीं है।"
                return
            }
            do {
                let local = try VideoLibrary.importFile(url, source: source)
                libraryVersion += 1
                selectedTab = .videos
                path = [.local(local)]
            } catch {
                banner = "फाइल नहीं खुल पाई: \(error.localizedDescription)"
            }
        } else if let yt = LinkRouter.youtubeID(url) {
            presentYouTubeChoice(yt)
        } else if let r = LinkRouter.route(for: url) {
            path = [r]
        }
    }

    func open(link text: String) {
        guard let url = LinkRouter.normalize(text) else {
            banner = "यह लिंक समझ नहीं आया। पूरा लिंक डालें (https://…)"
            return
        }
        if let yt = LinkRouter.youtubeID(url) {
            presentYouTubeChoice(yt)
            return
        }
        if let r = LinkRouter.route(for: url) { path.append(r) }
    }
}

enum LinkRouter {
    static func normalize(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue),
           let m = d.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let u = m.url {
            return u
        }
        if !s.isEmpty && !s.contains("://") { s = "https://" + s }
        guard let u = URL(string: s), u.host != nil else { return nil }
        return u
    }

    static func youtubeID(_ url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if host.hasSuffix("youtu.be") {
            let id = url.pathComponents.dropFirst().first
            return id.flatMap { $0.isEmpty ? nil : $0 }
        }
        guard host.contains("youtube.com") || host.contains("youtube-nocookie.com") else { return nil }
        if let v = comps?.queryItems?.first(where: { $0.name == "v" })?.value, !v.isEmpty { return v }
        let parts = url.pathComponents
        if let i = parts.firstIndex(where: { ["shorts", "live", "embed", "v"].contains($0) }), i + 1 < parts.count {
            return parts[i + 1]
        }
        return nil
    }

    static let mediaExtensions: Set<String> = MediaFormat.allPlayableExtensions

    static func route(for url: URL) -> Route? {
        if let id = youtubeID(url) { return .youtube(id) }
        if mediaExtensions.contains(url.pathExtension.lowercased()) || Downloader.looksLikeHLS(url) { return .download(url) }
        return .web(url)
    }
}

/// The app's own video library in Documents (`Documents/Videos/<Source>` + user folders in `Documents/`).
enum VideoLibrary {
    enum ImportSource: String {
        case files = "Files"
        case cameraRoll = "CameraRoll"
        case downloads = "Downloads"
        case shared = "Shared"
    }

    static var documentsRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var folder: URL {
        let f = documentsRoot.appendingPathComponent("Videos", isDirectory: true)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }

    static func folder(for source: ImportSource) -> URL {
        let f = folder.appendingPathComponent(source.rawValue, isDirectory: true)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }

    static func importFile(_ url: URL, source: ImportSource? = nil) throws -> URL {
        let fm = FileManager.default
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let stdPath = url.standardizedFileURL.path
        let docsPath = documentsRoot.standardizedFileURL.path

        // Already inside Documents (excluding temporary Inbox) -> keep in place
        if stdPath.hasPrefix(docsPath + "/") && !stdPath.contains("/Inbox/") {
            return url
        }

        let targetDir = source.map { folder(for: $0) } ?? folder
        let cleanName = url.lastPathComponent.isEmpty ? "video.\(url.pathExtension)" : url.lastPathComponent
        var dest = targetDir.appendingPathComponent(cleanName)
        if fm.fileExists(atPath: dest.path) {
            let a = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? Int64) ?? -1
            let b = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? -2
            if a > 0 && a == b {
                if url.path.contains("/Inbox/") { try? fm.removeItem(at: url) }
                return dest
            }
            let stem = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension
            let suffix = ext.isEmpty ? "" : ".\(ext)"
            dest = targetDir.appendingPathComponent("\(stem)-\(Int(Date().timeIntervalSince1970))\(suffix)")
        }

        // Fast O(1) move when iOS drops an "Open in / Copy to VaaniDub" file into Documents/Inbox
        if url.path.contains("/Inbox/") {
            if (try? fm.moveItem(at: url, to: dest)) != nil {
                return dest
            }
        }

        do {
            try fm.copyItem(at: url, to: dest)
        } catch {
            var coordErr: NSError?
            var copyErr: Error?
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordErr) { coordinatedURL in
                do {
                    try fm.copyItem(at: coordinatedURL, to: dest)
                } catch {
                    copyErr = error
                }
            }
            if let e = copyErr ?? coordErr {
                throw e
            }
        }

        if url.path.contains("/Inbox/") {
            try? fm.removeItem(at: url)
        }
        return dest
    }

    static func list() -> [URL] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey]
        var seen = Set<String>()
        var result: [URL] = []
        let skipDirs: Set<String> = ["Inbox", "voices"]

        func scanDirectory(_ dir: URL, depth: Int) {
            let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []
            for u in items {
                let name = u.lastPathComponent
                if name.hasPrefix(".") { continue }
                let vals = try? u.resourceValues(forKeys: Set(keys))
                if vals?.isDirectory == true {
                    if depth < 2 && !skipDirs.contains(name) {
                        scanDirectory(u, depth: depth + 1)
                    }
                    continue
                }
                guard MediaFormat.isSupportedFile(u) else { continue }
                let std = u.standardizedFileURL.path
                if seen.insert(std).inserted {
                    result.append(u)
                }
            }
        }

        _ = folder // ensure Videos exists
        scanDirectory(documentsRoot, depth: 0)

        return result.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
    }

    /// Human-readable source folder label for grouping in My Videos.
    static func sourceFolderName(for url: URL) -> String {
        let parent = url.deletingLastPathComponent().standardizedFileURL
        let docs = documentsRoot.standardizedFileURL
        let vids = folder.standardizedFileURL
        if parent == docs { return "Documents" }
        if parent == vids { return "अन्य वीडियो" }
        switch parent.lastPathComponent {
        case ImportSource.downloads.rawValue: return "डाउनलोड (Downloads)"
        case ImportSource.cameraRoll.rawValue: return "कैमरा रोल (Camera Roll)"
        case ImportSource.files.rawValue: return "फाइल्स (Files)"
        case ImportSource.shared.rawValue: return "शेयर किए गए (Shared)"
        default: return parent.lastPathComponent
        }
    }

    static func delete(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        Task {
            await VideoMetadataCache.shared.invalidate(for: url)
        }
        Task { @MainActor in
            WatchProgressStore.shared.remove(for: url)
        }
    }
}

// MARK: - Persistent Resume Position & Continue Watching Store

struct WatchProgressEntry: Codable, Equatable {
    var key: String
    var position: Double
    var duration: Double
    var updatedAt: Date

    var isCompleted: Bool {
        guard duration > 10 else { return false }
        return position >= duration - 6.0 || (position / duration) >= 0.96
    }

    var progressFraction: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, position / duration))
    }
}

@MainActor
final class WatchProgressStore: ObservableObject {
    static let shared = WatchProgressStore()

    @Published private(set) var entries: [String: WatchProgressEntry] = [:]
    private let defaultsKey = "watchProgress.v1"
    private var lastSavedAt: Double = 0

    private init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode([String: WatchProgressEntry].self, from: data) {
            entries = decoded
        }
    }

    /// Uses a path relative to `Documents/` so iOS sandbox container UUID changes across sideloads never break resume.
    nonisolated static func key(for url: URL) -> String {
        let docs = VideoLibrary.documentsRoot.standardizedFileURL.path
        let full = url.standardizedFileURL.path
        if full.hasPrefix(docs + "/") {
            return String(full.dropFirst(docs.count + 1))
        }
        return url.lastPathComponent
    }

    func record(url: URL, position: Double, duration: Double, force: Bool = false) {
        guard position.isFinite, position >= 1.5 else { return }
        let now = CFAbsoluteTimeGetCurrent()
        if !force && now - lastSavedAt < 2.5 { return }
        lastSavedAt = now

        let k = Self.key(for: url)
        let prevDur = entries[k]?.duration ?? 0
        let effDur = duration.isFinite && duration > 0 ? duration : prevDur
        entries[k] = WatchProgressEntry(key: k, position: position, duration: effDur, updatedAt: Date())
        persist()
    }

    func resumePosition(for url: URL) -> Double? {
        guard let e = entries[Self.key(for: url)] else { return nil }
        guard e.position >= 3.0, !e.isCompleted else { return nil }
        return e.position
    }

    func entry(for url: URL) -> WatchProgressEntry? {
        entries[Self.key(for: url)]
    }

    func remove(for url: URL) {
        let k = Self.key(for: url)
        if entries.removeValue(forKey: k) != nil {
            persist()
        }
    }

    func continueWatching(from allFiles: [URL]? = nil) -> [(url: URL, entry: WatchProgressEntry)] {
        let files = allFiles ?? VideoLibrary.list()
        var matched: [(url: URL, entry: WatchProgressEntry)] = []
        for u in files {
            if let e = entries[Self.key(for: u)], e.position >= 3.0, !e.isCompleted {
                matched.append((u, e))
            }
        }
        return matched.sorted { $0.entry.updatedAt > $1.entry.updatedAt }
    }

    private func persist() {
        // Bound stored history to 150 most recent videos
        if entries.count > 150 {
            let keep = entries.values.sorted { $0.updatedAt > $1.updatedAt }.prefix(120)
            entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0) })
        }
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}


/// Voice choices: `audio` = the offline voice used for every language ("" = none chosen);
/// `perLanguage` = iPhone voices (or "" = automatic) per language code.
struct VoiceChoices: Equatable {
    var perLanguage: [String: String]
    var audio: String

    /// Offline voices only reach Hindi and English (the languages their models can read).
    private static func crossLanguageOK(_ lang: String) -> Bool { lang == "hi" || lang == "en" }

    subscript(_ lang: String) -> String? {
        get {
            if !audio.isEmpty, Self.crossLanguageOK(lang) { return audio }
            return perLanguage[lang]
        }
        set {
            let v = newValue ?? ""
            if v.hasPrefix("pack:") {
                audio = v
            } else {
                if Self.crossLanguageOK(lang) { audio = "" }
                perLanguage[lang] = v
            }
        }
    }
}
