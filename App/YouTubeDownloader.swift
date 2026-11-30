import AVFoundation
import Foundation
import SwiftUI

// MARK: - Models

enum YouTubeDownloadMode: String, CaseIterable, Identifiable {
    case videoAudioMuxed
    case videoOnly
    case audioOnly
    case separateFiles

    var id: String { rawValue }

    var title: String {
        switch self {
        case .videoAudioMuxed: return "वीडियो + ऑडियो (एक फ़ाइल)"
        case .videoOnly: return "सिर्फ़ वीडियो"
        case .audioOnly: return "सिर्फ़ ऑडियो (m4a)"
        case .separateFiles: return "वीडियो और ऑडियो अलग-अलग"
        }
    }

    var subtitle: String {
        switch self {
        case .videoAudioMuxed: return "एक ही MP4 फ़ाइल में वीडियो और आवाज़"
        case .videoOnly: return "बिना आवाज़ के सिर्फ़ वीडियो MP4"
        case .audioOnly: return "सिर्फ़ ऑडियो फ़ाइल (.m4a)"
        case .separateFiles: return "वीडियो (.mp4) और ऑडियो (.m4a) दो अलग फ़ाइलें"
        }
    }

    var icon: String {
        switch self {
        case .videoAudioMuxed: return "film.fill"
        case .videoOnly: return "video.fill"
        case .audioOnly: return "waveform"
        case .separateFiles: return "square.stack.fill"
        }
    }
}

enum YouTubeQualityOption: String, CaseIterable, Identifiable {
    case p360
    case p720
    case p1080
    case best

    var id: String { rawValue }

    var title: String {
        switch self {
        case .p360: return "360p"
        case .p720: return "720p"
        case .p1080: return "1080p"
        case .best: return "सर्वश्रेष्ठ"
        }
    }

    var maxHeight: Int {
        switch self {
        case .p360: return 360
        case .p720: return 720
        case .p1080: return 1080
        case .best: return 4320
        }
    }
}

struct YouTubeStreamFormat: Sendable {
    let itag: Int
    let url: URL
    let mimeType: String
    let codecs: String
    let width: Int
    let height: Int
    let bitrate: Int
    let contentLength: Int64
    let isProgressive: Bool
    let isVideo: Bool
    let isAudio: Bool

    var isMP4Container: Bool { mimeType.lowercased().contains("mp4") }
    var isH264: Bool { codecs.lowercased().contains("avc1") }
    var isAAC: Bool { codecs.lowercased().contains("mp4a") }
}

struct YouTubeVideoInfo: Sendable {
    let videoId: String
    let title: String
    let author: String
    let durationSeconds: Int
    let progressiveStreams: [YouTubeStreamFormat]
    let videoStreams: [YouTubeStreamFormat]
    let audioStreams: [YouTubeStreamFormat]
    let userAgent: String

    var availableHeights: [Int] {
        var set = Set<Int>()
        for s in progressiveStreams where s.height > 0 { set.insert(s.height) }
        for s in videoStreams where s.height > 0 { set.insert(s.height) }
        return set.sorted()
    }
}

enum YouTubeExtractorError: LocalizedError {
    case blocked(String)
    case noStreams
    case downloadFailed(String)
    case muxFailed(String)

    var errorDescription: String? {
        switch self {
        case .blocked(let reason):
            return "YouTube ने इस वीडियो का डाउनलोड ब्लॉक किया है (\(reason))। आप इसे YouTube डब प्लेयर में लाइव देख सकते हैं।"
        case .noStreams:
            return "YouTube से इस वीडियो के डाउनलोड योग्य फॉर्मैट नहीं मिले। कृपया YouTube डब प्लेयर में चलाकर देखें।"
        case .downloadFailed(let msg):
            return "डाउनलोड पूरा नहीं हो पाया: \(msg)"
        case .muxFailed(let msg):
            return "वीडियो और ऑडियो जोड़ने में दिक्कत आई: \(msg)"
        }
    }
}

// MARK: - NewPipe-style InnerTube Player Extractor

enum YouTubeExtractor {
    private struct ClientSpec {
        let name: String
        let version: String
        let userAgent: String
        let context: [String: Any]
    }

    private static let clients: [ClientSpec] = [
        ClientSpec(
            name: "ANDROID_VR",
            version: "1.60.19",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            context: [
                "client": [
                    "clientName": "ANDROID_VR",
                    "clientVersion": "1.60.19",
                    "deviceMake": "Oculus",
                    "deviceModel": "Quest 3",
                    "osName": "Android",
                    "osVersion": "12L",
                    "androidSdkVersion": 32,
                    "hl": "hi",
                    "gl": "IN"
                ]
            ]
        ),
        ClientSpec(
            name: "IOS",
            version: "20.10.4",
            userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            context: [
                "client": [
                    "clientName": "IOS",
                    "clientVersion": "20.10.4",
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
                    "osName": "iPhone",
                    "osVersion": "18.3.2.22D82",
                    "hl": "hi",
                    "gl": "IN"
                ]
            ]
        ),
        ClientSpec(
            name: "ANDROID",
            version: "20.10.38",
            userAgent: "com.google.android.youtube/20.10.38 (Linux; U; Android 15) gzip",
            context: [
                "client": [
                    "clientName": "ANDROID",
                    "clientVersion": "20.10.38",
                    "androidSdkVersion": 35,
                    "hl": "hi",
                    "gl": "IN"
                ]
            ]
        )
    ]

    static func fetchInfo(videoId: String) async throws -> YouTubeVideoInfo {
        var lastBlockReason: String?
        let playerURL = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 30
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        for spec in clients {
            if Task.isCancelled { throw CancellationError() }
            var req = URLRequest(url: playerURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(spec.userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")

            let bodyObj: [String: Any] = [
                "context": spec.context,
                "videoId": videoId,
                "contentCheckOk": true,
                "racyCheckOk": true
            ]
            guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj) else { continue }
            req.httpBody = bodyData

            do {
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    lastBlockReason = "HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)"
                    continue
                }
                guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

                if let playability = root["playabilityStatus"] as? [String: Any] {
                    let status = (playability["status"] as? String) ?? ""
                    if status != "OK" {
                        let reason = (playability["reason"] as? String)
                            ?? ((playability["messages"] as? [String])?.first)
                            ?? status
                        if !reason.isEmpty { lastBlockReason = reason }
                        continue
                    }
                }

                if let info = parsePlayerResponse(root, videoId: videoId, userAgent: spec.userAgent),
                   (!info.progressiveStreams.isEmpty || !info.videoStreams.isEmpty || !info.audioStreams.isEmpty) {
                    return info
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastBlockReason = error.localizedDescription
                continue
            }
        }

        if let reason = lastBlockReason, !reason.isEmpty {
            throw YouTubeExtractorError.blocked(reason)
        }
        throw YouTubeExtractorError.noStreams
    }

    private static func parsePlayerResponse(_ root: [String: Any], videoId: String, userAgent: String) -> YouTubeVideoInfo? {
        let details = root["videoDetails"] as? [String: Any]
        let title = (details?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "YouTube-\(videoId)"
        let author = (details?["author"] as? String) ?? ""
        let durSec = Int((details?["lengthSeconds"] as? String) ?? "") ?? 0

        guard let streaming = root["streamingData"] as? [String: Any] else { return nil }
        let rawProg = (streaming["formats"] as? [[String: Any]]) ?? []
        let rawAdapt = (streaming["adaptiveFormats"] as? [[String: Any]]) ?? []

        let prog = rawProg.compactMap { parseFormat($0, isProgressive: true) }
        let adapt = rawAdapt.compactMap { parseFormat($0, isProgressive: false) }

        let videoOnly = adapt.filter { $0.isVideo && !$0.isAudio }
        let audioOnly = adapt.filter { $0.isAudio && !$0.isVideo }

        return YouTubeVideoInfo(
            videoId: videoId,
            title: title.isEmpty ? "YouTube-\(videoId)" : title,
            author: author,
            durationSeconds: durSec,
            progressiveStreams: prog,
            videoStreams: videoOnly,
            audioStreams: audioOnly,
            userAgent: userAgent
        )
    }

    private static func parseFormat(_ d: [String: Any], isProgressive: Bool) -> YouTubeStreamFormat? {
        guard let rawUrl = d["url"] as? String, !rawUrl.isEmpty, let url = URL(string: rawUrl) else {
            return nil
        }
        let fullMime = (d["mimeType"] as? String) ?? ""
        let mimeParts = fullMime.split(separator: ";", maxSplits: 1)
        let mime = mimeParts.first.map { String($0).trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        let codecsPart = mimeParts.count > 1 ? String(mimeParts[1]) : ""
        let isVideo = mime.hasPrefix("video/")
        let isAudio = mime.hasPrefix("audio/") || isProgressive
        let itag = (d["itag"] as? Int) ?? 0
        let width = (d["width"] as? Int) ?? 0
        let height = (d["height"] as? Int) ?? 0
        let bitrate = (d["bitrate"] as? Int) ?? (d["averageBitrate"] as? Int) ?? 0
        let clStr = (d["contentLength"] as? String) ?? ""
        let contentLength = Int64(clStr) ?? (d["contentLength"] as? Int64) ?? 0

        return YouTubeStreamFormat(
            itag: itag,
            url: url,
            mimeType: mime,
            codecs: codecsPart,
            width: width,
            height: height,
            bitrate: bitrate,
            contentLength: contentLength,
            isProgressive: isProgressive,
            isVideo: isVideo,
            isAudio: isAudio
        )
    }

    static func pickProgressive(from info: YouTubeVideoInfo, quality: YouTubeQualityOption) -> YouTubeStreamFormat? {
        let mp4 = info.progressiveStreams.filter { $0.isMP4Container }
        let pool = mp4.isEmpty ? info.progressiveStreams : mp4
        guard !pool.isEmpty else { return nil }
        if quality == .best {
            return pool.max(by: { ($0.height, $0.bitrate) < ($1.height, $1.bitrate) })
        }
        let capped = pool.filter { $0.height <= quality.maxHeight }
        return (capped.isEmpty ? pool : capped).max(by: { ($0.height, $0.bitrate) < ($1.height, $1.bitrate) })
    }

    static func pickAdaptiveVideo(from info: YouTubeVideoInfo, quality: YouTubeQualityOption) -> YouTubeStreamFormat? {
        // Prefer MP4 (H.264 avc1 first, then other MP4) so AVMutableComposition & AVPlayer work everywhere
        let h264 = info.videoStreams.filter { $0.isMP4Container && $0.isH264 }
        let mp4 = info.videoStreams.filter { $0.isMP4Container }
        let pool = !h264.isEmpty ? h264 : (!mp4.isEmpty ? mp4 : info.videoStreams)
        guard !pool.isEmpty else { return nil }
        let capped = pool.filter { $0.height <= quality.maxHeight }
        let chosenPool = capped.isEmpty ? pool : capped
        return chosenPool.max(by: { ($0.height, $0.bitrate) < ($1.height, $1.bitrate) })
    }

    static func pickAudio(from info: YouTubeVideoInfo) -> YouTubeStreamFormat? {
        let m4a = info.audioStreams.filter { $0.isMP4Container && $0.isAAC }
        let mp4 = info.audioStreams.filter { $0.isMP4Container }
        let pool = !m4a.isEmpty ? m4a : (!mp4.isEmpty ? mp4 : info.audioStreams)
        return pool.max(by: { $0.bitrate < $1.bitrate })
    }

    static func sanitizedStem(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "[^\\p{L}\\p{N}._\\- ]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "YouTube-Video" : String(cleaned.prefix(56))
    }
}

// MARK: - Download & On-Device AVFoundation Mux Controller

@MainActor
final class YouTubeDownloadController: ObservableObject {
    @Published var loadingInfo = true
    @Published var info: YouTubeVideoInfo?
    @Published var mode: YouTubeDownloadMode = .videoAudioMuxed
    @Published var quality: YouTubeQualityOption = .p720
    @Published var isDownloading = false
    @Published var progress: Double = 0
    @Published var statusText = "YouTube फॉर्मैट ला रहा हूँ…"
    @Published var errorText: String?
    @Published var savedFiles: [URL] = []

    let videoId: String
    private var loadTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?

    init(videoId: String) {
        self.videoId = videoId
    }

    func loadFormats() {
        guard loadTask == nil else { return }
        loadingInfo = true
        errorText = nil
        statusText = "YouTube फॉर्मैट ला रहा हूँ…"
        let vid = videoId
        loadTask = Task { @MainActor [weak self] in
            defer { self?.loadTask = nil }
            do {
                let fetched = try await YouTubeExtractor.fetchInfo(videoId: vid)
                guard !Task.isCancelled, let self else { return }
                self.info = fetched
                self.loadingInfo = false
                self.statusText = ""
            } catch is CancellationError {
                return
            } catch {
                guard let self else { return }
                self.loadingInfo = false
                self.errorText = error.localizedDescription
            }
        }
    }

    func cancel() {
        loadTask?.cancel(); loadTask = nil
        downloadTask?.cancel(); downloadTask = nil
        isDownloading = false
        statusText = "डाउनलोड रद्द किया गया"
    }

    func startDownload(onComplete: @escaping ([URL]) -> Void) {
        guard let info, !isDownloading else { return }
        isDownloading = true
        progress = 0
        errorText = nil
        savedFiles = []

        let chosenMode = mode
        let chosenQuality = quality

        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isDownloading = false
                self.downloadTask = nil
            }
            do {
                let outputs = try await self.executeDownload(info: info, mode: chosenMode, quality: chosenQuality)
                guard !Task.isCancelled else { return }
                self.progress = 1.0
                self.savedFiles = outputs
                self.statusText = "डाउनलोड पूरा — मेरी वीडियो में सेव हो गया!"
                onComplete(outputs)
            } catch is CancellationError {
                self.statusText = "डाउनलोड रद्द किया गया"
            } catch {
                self.errorText = error.localizedDescription
            }
        }
    }

    private func uniqueDest(stem: String, ext: String) -> URL {
        let dir = VideoLibrary.folder(for: .downloads)
        var dest = dir.appendingPathComponent("\(stem).\(ext)")
        if FileManager.default.fileExists(atPath: dest.path) {
            dest = dir.appendingPathComponent("\(stem)-\(Int(Date().timeIntervalSince1970)).\(ext)")
        }
        return dest
    }

    private func executeDownload(
        info: YouTubeVideoInfo,
        mode: YouTubeDownloadMode,
        quality: YouTubeQualityOption
    ) async throws -> [URL] {
        let stem = YouTubeExtractor.sanitizedStem(info.title)
        let ua = info.userAgent

        switch mode {
        case .audioOnly:
            guard let audio = YouTubeExtractor.pickAudio(from: info) else {
                throw YouTubeExtractorError.noStreams
            }
            let ext = audio.isMP4Container ? "m4a" : "webm"
            let dest = uniqueDest(stem: "\(stem)-audio", ext: ext)
            statusText = "ऑडियो (m4a) डाउनलोड हो रहा है…"
            try await streamDownload(from: audio.url, expectedBytes: audio.contentLength, userAgent: ua, to: dest) { [weak self] frac in
                self?.progress = frac
            }
            return [dest]

        case .videoOnly:
            guard let video = YouTubeExtractor.pickAdaptiveVideo(from: info, quality: quality)
                    ?? YouTubeExtractor.pickProgressive(from: info, quality: quality) else {
                throw YouTubeExtractorError.noStreams
            }
            let ext = video.isMP4Container ? "mp4" : "webm"
            let qTag = video.height > 0 ? "\(video.height)p" : quality.title
            let dest = uniqueDest(stem: "\(stem)-\(qTag)-video", ext: ext)
            statusText = "वीडियो (\(qTag)) डाउनलोड हो रहा है…"
            try await streamDownload(from: video.url, expectedBytes: video.contentLength, userAgent: ua, to: dest) { [weak self] frac in
                self?.progress = frac
            }
            return [dest]

        case .separateFiles:
            guard let video = YouTubeExtractor.pickAdaptiveVideo(from: info, quality: quality)
                    ?? YouTubeExtractor.pickProgressive(from: info, quality: quality),
                  let audio = YouTubeExtractor.pickAudio(from: info) else {
                throw YouTubeExtractorError.noStreams
            }
            let vExt = video.isMP4Container ? "mp4" : "webm"
            let aExt = audio.isMP4Container ? "m4a" : "webm"
            let qTag = video.height > 0 ? "\(video.height)p" : quality.title
            let vDest = uniqueDest(stem: "\(stem)-\(qTag)-video", ext: vExt)
            let aDest = uniqueDest(stem: "\(stem)-audio", ext: aExt)

            statusText = "वीडियो (\(qTag)) डाउनलोड हो रहा है (1/2)…"
            try await streamDownload(from: video.url, expectedBytes: video.contentLength, userAgent: ua, to: vDest) { [weak self] frac in
                self?.progress = frac * 0.75
            }

            statusText = "ऑडियो (m4a) डाउनलोड हो रहा है (2/2)…"
            try await streamDownload(from: audio.url, expectedBytes: audio.contentLength, userAgent: ua, to: aDest) { [weak self] frac in
                self?.progress = 0.75 + frac * 0.25
            }
            return [vDest, aDest]

        case .videoAudioMuxed:
            // Prefer progressive muxed stream when it already satisfies the requested quality
            let prog = YouTubeExtractor.pickProgressive(from: info, quality: quality)
            let adaptV = YouTubeExtractor.pickAdaptiveVideo(from: info, quality: quality)
            let adaptA = YouTubeExtractor.pickAudio(from: info)

            let useProgressive: Bool
            if let prog {
                if quality == .p360 || adaptV == nil || adaptA == nil {
                    useProgressive = true
                } else if let av = adaptV, prog.height >= av.height {
                    useProgressive = true
                } else {
                    useProgressive = false
                }
            } else {
                useProgressive = false
            }

            if useProgressive, let prog {
                let qTag = prog.height > 0 ? "\(prog.height)p" : quality.title
                let dest = uniqueDest(stem: "\(stem)-\(qTag)", ext: "mp4")
                statusText = "वीडियो + ऑडियो (\(qTag)) डाउनलोड हो रहा है…"
                try await streamDownload(from: prog.url, expectedBytes: prog.contentLength, userAgent: ua, to: dest) { [weak self] frac in
                    self?.progress = frac
                }
                return [dest]
            }

            // Otherwise download adaptive video + adaptive audio and mux on-device via AVMutableComposition!
            guard let video = adaptV, let audio = adaptA else {
                throw YouTubeExtractorError.noStreams
            }
            let tmpDir = FileManager.default.temporaryDirectory
            let tmpV = tmpDir.appendingPathComponent("vd_yt_v_\(UUID().uuidString).mp4")
            let tmpA = tmpDir.appendingPathComponent("vd_yt_a_\(UUID().uuidString).m4a")
            defer {
                try? FileManager.default.removeItem(at: tmpV)
                try? FileManager.default.removeItem(at: tmpA)
            }

            let qTag = video.height > 0 ? "\(video.height)p" : quality.title
            statusText = "वीडियो (\(qTag)) डाउनलोड हो रहा है…"
            try await streamDownload(from: video.url, expectedBytes: video.contentLength, userAgent: ua, to: tmpV) { [weak self] frac in
                self?.progress = frac * 0.72
            }

            statusText = "ऑडियो (m4a) डाउनलोड हो रहा है…"
            try await streamDownload(from: audio.url, expectedBytes: audio.contentLength, userAgent: ua, to: tmpA) { [weak self] frac in
                self?.progress = 0.72 + frac * 0.18
            }

            statusText = "वीडियो और ऑडियो जोड़े जा रहे हैं…"
            progress = 0.92
            let finalDest = uniqueDest(stem: "\(stem)-\(qTag)", ext: "mp4")
            try await Self.muxVideoAndAudio(videoURL: tmpV, audioURL: tmpA, outputURL: finalDest)
            progress = 1.0
            return [finalDest]
        }
    }

    /// Streams a YouTube media URL in 64 KB chunks to disk off the main actor.
    private func streamDownload(
        from url: URL,
        expectedBytes: Int64,
        userAgent: String,
        to dest: URL,
        onProgress: @escaping @MainActor (Double) -> Void
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 30
            cfg.timeoutIntervalForResource = 60 * 30
            let session = URLSession(configuration: cfg)
            defer { session.finishTasksAndInvalidate() }

            var req = URLRequest(url: url)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")

            let (bytes, response) = try await session.bytes(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                throw YouTubeExtractorError.downloadFailed("YouTube ने अनुरोध अस्वीकार किया (HTTP \(code))")
            }

            let total = http.expectedContentLength > 0 ? http.expectedContentLength : expectedBytes
            let partURL = dest.appendingPathExtension("part")
            try? FileManager.default.removeItem(at: partURL)
            FileManager.default.createFile(atPath: partURL.path, contents: nil)

            let fh = try FileHandle(forWritingTo: partURL)
            var succeeded = false
            defer {
                try? fh.close()
                if !succeeded { try? FileManager.default.removeItem(at: partURL) }
            }

            var buffer = Data()
            buffer.reserveCapacity(65_536)
            var written: Int64 = 0
            var lastUIReport = CFAbsoluteTimeGetCurrent()

            for try await byte in bytes {
                if Task.isCancelled { throw CancellationError() }
                buffer.append(byte)
                if buffer.count >= 65_536 {
                    try fh.write(contentsOf: buffer)
                    written += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastUIReport >= 0.15 {
                        lastUIReport = now
                        let frac = total > 0 ? min(0.99, Double(written) / Double(total)) : 0
                        await MainActor.run { onProgress(frac) }
                    }
                }
            }
            if !buffer.isEmpty {
                try fh.write(contentsOf: buffer)
                written += Int64(buffer.count)
            }
            try fh.close()
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: partURL, to: dest)
            succeeded = true
            await MainActor.run { onProgress(1.0) }
        }.value
    }

    /// Muxes separate adaptive video + m4a audio files into one MP4 using AVMutableComposition + passthrough export.
    nonisolated private static func muxVideoAndAudio(videoURL: URL, audioURL: URL, outputURL: URL) async throws {
        let comp = AVMutableComposition()
        let vAsset = AVURLAsset(url: videoURL)
        let aAsset = AVURLAsset(url: audioURL)

        let vTracks = try await vAsset.loadTracks(withMediaType: .video)
        let aTracks = try await aAsset.loadTracks(withMediaType: .audio)
        guard let vSrc = vTracks.first, let aSrc = aTracks.first else {
            throw YouTubeExtractorError.muxFailed("वीडियो या ऑडियो ट्रैक नहीं मिला।")
        }

        let vDur = try await vAsset.load(.duration)
        let aDur = try await aAsset.load(.duration)
        let dur = CMTimeMinimum(vDur, aDur)
        let range = CMTimeRange(start: .zero, duration: dur.isValid && dur.seconds > 0 ? dur : vDur)

        guard let vDst = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let aDst = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw YouTubeExtractorError.muxFailed("कम्पोज़िशन ट्रैक नहीं बन पाया।")
        }

        try vDst.insertTimeRange(range, of: vSrc, at: .zero)
        try aDst.insertTimeRange(range, of: aSrc, at: .zero)
        if let transform = try? await vSrc.load(.preferredTransform) {
            vDst.preferredTransform = transform
        }

        try? FileManager.default.removeItem(at: outputURL)

        let presets = [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]
        var lastErr: Error?
        for preset in presets {
            guard let exporter = AVAssetExportSession(asset: comp, presetName: preset) else { continue }
            guard exporter.supportedFileTypes.contains(.mp4) else { continue }
            exporter.outputURL = outputURL
            exporter.outputFileType = .mp4
            exporter.shouldOptimizeForNetworkUse = true
            try? FileManager.default.removeItem(at: outputURL)
            await exporter.export()
            if exporter.status == .completed {
                return
            }
            lastErr = exporter.error
        }
        throw YouTubeExtractorError.muxFailed(lastErr?.localizedDescription ?? "MP4 एक्सपोर्ट फेल हुआ।")
    }
}

// MARK: - YouTube Download Sheet UI

struct YouTubeDownloadSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var ctrl: YouTubeDownloadController
    var embedded: Bool = false
    var onDismissOverlay: (() -> Void)? = nil

    init(videoId: String, embedded: Bool = false, onDismissOverlay: (() -> Void)? = nil) {
        _ctrl = StateObject(wrappedValue: YouTubeDownloadController(videoId: videoId))
        self.embedded = embedded
        self.onDismissOverlay = onDismissOverlay
    }

    private func closeSheet() {
        ctrl.cancel()
        if let onDismissOverlay {
            onDismissOverlay()
        } else if !embedded {
            dismiss()
        }
    }

    var body: some View {
        Group {
            if embedded {
                contentBody
            } else {
                NavigationStack {
                    contentBody
                        .navigationTitle("YouTube डाउनलोड")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("बंद करें") {
                                    closeSheet()
                                }
                            }
                        }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { ctrl.loadFormats() }
        .onDisappear {
            if ctrl.isDownloading { ctrl.cancel() }
        }
    }

    private var contentBody: some View {
        ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Permission notice
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(Theme.accent)
                        Text("सिर्फ़ वही वीडियो डाउनलोड करें जिनकी आपको अनुमति है")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))

                    if ctrl.loadingInfo {
                        VStack(spacing: 12) {
                            ProgressView().tint(Theme.accent).controlSize(.large)
                            Text(ctrl.statusText)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                    } else if let err = ctrl.errorText, ctrl.info == nil {
                        errorCard(err)
                    } else if let info = ctrl.info {
                        // Video metadata header
                        VStack(alignment: .leading, spacing: 4) {
                            Text(info.title)
                                .font(.headline)
                                .foregroundStyle(.white)
                                .lineLimit(2)
                            HStack(spacing: 8) {
                                if !info.author.isEmpty {
                                    Text(info.author)
                                }
                                if info.durationSeconds > 0 {
                                    Text("· \(LocalDubSession.clock(Double(info.durationSeconds)))")
                                        .monospacedDigit()
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.65))
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))

                        // 4 Download mode options
                        VStack(alignment: .leading, spacing: 8) {
                            Text("डाउनलोड विकल्प चुनें")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Theme.accent)

                            ForEach(YouTubeDownloadMode.allCases) { m in
                                Button {
                                    VDHaptics.select()
                                    ctrl.mode = m
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: m.icon)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(ctrl.mode == m ? Theme.onAccent : Theme.accent)
                                            .frame(width: 34, height: 34)
                                            .background(ctrl.mode == m ? Theme.accent : Theme.elevated, in: Circle())

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(m.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.white)
                                            Text(m.subtitle)
                                                .font(.caption2)
                                                .foregroundStyle(.white.opacity(0.65))
                                        }
                                        Spacer()
                                        Image(systemName: ctrl.mode == m ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(ctrl.mode == m ? Theme.accent : .white.opacity(0.35))
                                    }
                                    .padding(12)
                                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12)
                                            .strokeBorder(ctrl.mode == m ? Theme.accent : Theme.border, lineWidth: ctrl.mode == m ? 1.4 : 1)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(ctrl.isDownloading)
                            }
                        }

                        // Quality picker (when video is included)
                        if ctrl.mode != .audioOnly {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("वीडियो क्वालिटी")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Theme.accent)
                                HStack(spacing: 8) {
                                    ForEach(YouTubeQualityOption.allCases) { q in
                                        Button {
                                            VDHaptics.select()
                                            ctrl.quality = q
                                        } label: {
                                            Text(q.title)
                                                .font(.caption.weight(.bold))
                                                .frame(maxWidth: .infinity, minHeight: 42)
                                                .background(ctrl.quality == q ? Theme.accent : Theme.elevated, in: RoundedRectangle(cornerRadius: 10))
                                                .foregroundStyle(ctrl.quality == q ? Theme.onAccent : .white)
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(ctrl.isDownloading)
                                    }
                                }
                            }
                        } else {
                            HStack {
                                Image(systemName: "music.note")
                                    .foregroundStyle(Theme.accent)
                                Text("ऑडियो फॉर्मैट: M4A (उच्च गुणवत्ता)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                        }

                        // Progress / Error / Done
                        if ctrl.isDownloading {
                            VStack(alignment: .leading, spacing: 10) {
                                ProgressView(value: min(1, max(0, ctrl.progress)))
                                    .tint(Theme.accent)
                                HStack {
                                    Text(ctrl.statusText)
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.85))
                                    Spacer()
                                    Text("\(Int((ctrl.progress * 100).rounded()))%")
                                        .font(.caption.monospacedDigit().weight(.bold))
                                        .foregroundStyle(Theme.accent)
                                }
                                Button(role: .destructive) {
                                    ctrl.cancel()
                                } label: {
                                    Label("रद्द करें", systemImage: "xmark.circle")
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                }
                                .buttonStyle(.bordered)
                            }
                            .padding(14)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                        } else if !ctrl.savedFiles.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Label(ctrl.statusText, systemImage: "checkmark.circle.fill")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Theme.accent)
                                ForEach(ctrl.savedFiles, id: \.self) { file in
                                    Text("• \(file.lastPathComponent)")
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.85))
                                        .lineLimit(1)
                                }
                                HStack(spacing: 10) {
                                    if let first = ctrl.savedFiles.first {
                                        Button {
                                            if let onDismissOverlay { onDismissOverlay() } else if !embedded { dismiss() }
                                            state.selectedTab = .videos
                                            state.path.append(.local(first))
                                        } label: {
                                            Label("चलाएँ और डब करें", systemImage: "play.fill")
                                                .fontWeight(.bold)
                                                .frame(maxWidth: .infinity, minHeight: 46)
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(Theme.accent)
                                        .foregroundStyle(Theme.onAccent)
                                    }
                                    Button("मेरी वीडियो") {
                                        if let onDismissOverlay { onDismissOverlay() } else if !embedded { dismiss() }
                                        state.path.removeAll()
                                        state.selectedTab = .videos
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(Theme.accent)
                                    .frame(minHeight: 46)
                                }
                            }
                            .padding(14)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                        } else {
                            if let err = ctrl.errorText {
                                errorCard(err)
                            }

                            Button {
                                VDHaptics.tap()
                                ctrl.startDownload { _ in
                                    state.libraryVersion += 1
                                }
                            } label: {
                                Label("डाउनलोड शुरू करें", systemImage: "arrow.down.circle.fill")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity, minHeight: 50)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                            .foregroundStyle(Theme.onAccent)
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.deep.ignoresSafeArea())
    }

    private func errorCard(_ msg: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(msg, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(Theme.gold)
                .lineSpacing(3)

            HStack(spacing: 10) {
                Button("फिर से कोशिश करें") {
                    ctrl.loadFormats()
                }
                .buttonStyle(.bordered)
                .tint(Theme.accent)

                Button("YouTube प्लेयर में खोलें") {
                    if let onDismissOverlay { onDismissOverlay() } else if !embedded { dismiss() }
                    state.path.append(.youtube(ctrl.videoId))
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .foregroundStyle(Theme.onAccent)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - Non-Modal Top-Level Overlays (Always Above WebView / YouTube, Never Pauses Video)

/// Two-choice overlay shown when a YouTube link is entered, pasted, or shared in:
/// "देखें और डब करें" or "डाउनलोड".
struct YouTubeChoiceOverlay: View {
    let videoId: String
    let onWatchAndDub: () -> Void
    let onDownload: () -> Void
    let onDismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.48)
                .ignoresSafeArea()
                .onTapGesture {
                    VDHaptics.tap()
                    onDismiss()
                }

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "play.rectangle.fill")
                        .font(.title3)
                        .foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("YouTube लिंक")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text("आप क्या करना चाहते हैं?")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.68))
                    }
                    Spacer()
                    Button {
                        VDHaptics.tap()
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }

                Button {
                    VDHaptics.tap()
                    onWatchAndDub()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "play.fill")
                            .font(.headline)
                        Text("देखें और डब करें")
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .foregroundStyle(Theme.onAccent)

                Button {
                    VDHaptics.tap()
                    onDownload()
                } label: {
                    VStack(spacing: 2) {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.headline)
                            Text("डाउनलोड")
                                .font(.headline)
                        }
                        Text("वीडियो+ऑडियो · सिर्फ़ वीडियो · सिर्फ़ ऑडियो · अलग-अलग")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.72))
                    }
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .padding(.vertical, 4)
                    .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Theme.accent.opacity(0.6), lineWidth: 1.2)
                    )
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
            .padding(18)
            .frame(maxWidth: 460)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Theme.card)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.65), radius: 20, y: 6)
            )
            .padding(.horizontal, 14)
            .padding(.bottom, 16)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
        .preferredColorScheme(.dark)
    }
}

/// Non-modal in-window bottom sheet overlay for the 4-mode YouTube downloader.
/// Renders directly inside RootView's top ZStack so it ALWAYS floats above any WKWebView/YouTube
/// player (inline or fullscreen) and NEVER triggers UIKit modal presentation that pauses video playback.
struct YouTubeDownloadOverlay: View {
    @EnvironmentObject var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let videoId: String
    let onDismiss: () -> Void

    var body: some View {
        GeometryReader { geo in
            let maxH = min(max(320, geo.size.height - geo.safeAreaInsets.top - 24), 700)
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.5)
                    .ignoresSafeArea()
                    .onTapGesture {
                        VDHaptics.tap()
                        onDismiss()
                    }

                VStack(spacing: 0) {
                    // Sticky header
                    HStack(spacing: 10) {
                        Label("YouTube डाउनलोड", systemImage: "arrow.down.circle.fill")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Spacer()
                        Button("बंद करें") {
                            VDHaptics.tap()
                            onDismiss()
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(minHeight: 44)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(Theme.card)

                    Divider().background(Theme.border)

                    YouTubeDownloadSheet(videoId: videoId, embedded: true, onDismissOverlay: onDismiss)
                        .id(videoId)
                        .environmentObject(state)
                }
                .frame(maxWidth: 540)
                .frame(maxHeight: maxH)
                .background(Theme.deep)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.65), radius: 22, y: 6)
                .padding(.horizontal, 8)
                .padding(.bottom, max(8, geo.safeAreaInsets.bottom))
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .preferredColorScheme(.dark)
    }
}
