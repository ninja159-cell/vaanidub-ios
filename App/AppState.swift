import Foundation
import SwiftUI

enum Route: Hashable {
    case local(URL)          // a video file on the phone
    case youtube(String)     // YouTube video id
    case web(URL)            // any other web page (in-app browser)
    case download(URL)       // a direct video link: download, then play as local
}

enum VoiceMode: String, CaseIterable, Identifiable {
    case narrator, perChar
    var id: String { rawValue }
    var title: String { self == .narrator ? "कहानीकार (एक आवाज़)" : "किरदार के हिसाब से" }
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
    @Published var banner: String?

    private static let d = UserDefaults.standard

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
    @Published var origVolume: Double = (AppState.d.object(forKey: "origVolume") as? Double) ?? 0.25 {
        didSet { AppState.d.set(origVolume, forKey: "origVolume") }
    }
    @Published var autoSlow: Bool = (AppState.d.object(forKey: "autoSlow") as? Bool) ?? true {
        didSet { AppState.d.set(autoSlow, forKey: "autoSlow") }
    }
    @Published var ytMuteWhileSpeaking: Bool = (AppState.d.object(forKey: "ytMute") as? Bool) ?? true {
        didSet { AppState.d.set(ytMuteWhileSpeaking, forKey: "ytMute") }
    }
    /// Chosen voice identifier per language ("" = automatic best voice)
    @Published var voiceIDs: [String: String] = (AppState.d.dictionary(forKey: "voiceIDs") as? [String: String]) ?? [:] {
        didSet { AppState.d.set(voiceIDs, forKey: "voiceIDs") }
    }

    // MARK: - Opening things

    /// Formats iPhone's own player (AVFoundation) can actually play. .mkv / .webm / .avi are not
    /// among them, so we tell the person instead of opening something that would never play.
    static let playableExtensions: Set<String> = ["mp4", "m4v", "mov", "qt", "m4a", "mp3", "wav", "aac", "caf", "aif", "aiff", "3gp"]

    /// Entry point for anything arriving from outside: the share extension (vaanidub://…), an
    /// "Open in VaaniDub" file, or a link.
    func handleIncoming(_ url: URL) {
        if url.scheme == "vaanidub" {
            if let link = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value {
                open(link: link)
            }
            drainSharedInbox()
        } else {
            open(url: url)
        }
    }

    /// Files the share extension dropped into the shared App Group inbox. Called when the app
    /// becomes active, so a video shared from Telegram is waiting to play the next time VaaniDub opens.
    func drainSharedInbox() {
        let files = SharedBox.drain()
        guard !files.isEmpty else { return }
        var firstPlayable: URL?
        var skipped: [String] = []
        for f in files {
            if Self.playableExtensions.contains(f.pathExtension.lowercased()) {
                if let local = try? VideoLibrary.importFile(f) { firstPlayable = firstPlayable ?? local }
            } else {
                skipped.append(f.pathExtension.uppercased())
            }
            try? FileManager.default.removeItem(at: f)
        }
        if let local = firstPlayable {
            path = [.local(local)]
        } else if let ext = skipped.first {
            banner = "यह फॉर्मैट (.\(ext.lowercased())) iPhone पर नहीं चलता — कृपया वीडियो mp4 में भेजें।"
        }
    }

    /// Called for files shared/opened from other apps (Telegram, Files, …) and for links.
    func open(url: URL) {
        if url.isFileURL {
            if !Self.playableExtensions.contains(url.pathExtension.lowercased()) {
                banner = "यह फॉर्मैट (.\(url.pathExtension.lowercased())) iPhone पर नहीं चलता — कृपया वीडियो mp4 में भेजें।"
                return
            }
            do {
                let local = try VideoLibrary.importFile(url)
                path = [.local(local)]
            } catch {
                banner = "फाइल नहीं खुल पाई: \(error.localizedDescription)"
            }
        } else if let r = LinkRouter.route(for: url) {
            path = [r]
        }
    }

    func open(link text: String) {
        guard let url = LinkRouter.normalize(text) else {
            banner = "यह लिंक समझ नहीं आया। पूरा लिंक डालें (https://…)"
            return
        }
        if let r = LinkRouter.route(for: url) { path.append(r) }
    }
}

enum LinkRouter {
    static func normalize(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // a shared text often has words around the link: take the first URL in it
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

    static let mediaExtensions: Set<String> = ["mp4", "m4v", "mov", "m4a", "mp3", "wav", "aac", "3gp"]

    static func route(for url: URL) -> Route? {
        if let id = youtubeID(url) { return .youtube(id) }
        if mediaExtensions.contains(url.pathExtension.lowercased()) { return .download(url) }
        return .web(url)
    }
}

/// The app's own video folder (Documents/Videos). Shared files are copied here.
enum VideoLibrary {
    static var folder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let f = docs.appendingPathComponent("Videos", isDirectory: true)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }

    static func importFile(_ url: URL) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if url.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL { return url }
        var dest = folder.appendingPathComponent(url.lastPathComponent)
        if FileManager.default.fileExists(atPath: dest.path) {
            // same name: keep the existing copy if it is the same size
            let a = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? -1
            let b = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? -2
            if a == b { return dest }
            let stem = url.deletingPathExtension().lastPathComponent
            dest = folder.appendingPathComponent("\(stem)-\(Int(Date().timeIntervalSince1970)).\(url.pathExtension)")
        }
        try FileManager.default.copyItem(at: url, to: dest)
        // files opened from other apps land in Documents/Inbox: remove that copy
        if url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) }
        return dest
    }

    static func list() -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return items
            .filter { !$0.lastPathComponent.hasPrefix(".") && !$0.pathExtension.lowercased().hasSuffix("json") }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
                return a > b
            }
    }
}
