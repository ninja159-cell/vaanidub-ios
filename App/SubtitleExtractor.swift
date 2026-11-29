import Compression
import Foundation

struct SubtitleCue: Sendable, Equatable {
    var start: Double
    var end: Double
    var text: String          // speech text for translation/TTS (empty when tag-only)
    var displayText: String   // display text for captions (preserves [MUSIC], (laughs), ♪…)
    var speakable: Bool       // false for SDH tag-only lines: shown, not dubbed

    init(start: Double, end: Double, text: String, displayText: String? = nil, speakable: Bool = true) {
        self.start = start
        self.end = end
        self.text = text
        self.displayText = displayText ?? text
        self.speakable = speakable
    }
}

struct ExtractedSubtitles: Sendable {
    var trackID: String
    var language: String?
    var cues: [SubtitleCue]
    var availableTracks: [SubtitleTrackOption]
}

struct SubtitleCatalog: Sendable {
    var textTracks: [SubtitleTrackOption]
    var imageTracks: [SubtitleTrackOption]

    var hasTextSubtitles: Bool { !textTracks.isEmpty }
    var hasImageSubtitles: Bool { !imageTracks.isEmpty }
}

/// Extracts text subtitles (sidecar .srt/.vtt/.ass/.ssa or embedded Matroska .mkv/.webm S_TEXT/* tracks),
/// lists all text & image (PGS/VobSub) tracks, extracts image-subtitle packet timestamps, and reads MKV duration
/// without spinning up a full video decode pass.
enum SubtitleExtractor {
    private nonisolated static let textCodecs: Set<String> = [
        "S_TEXT/UTF8", "S_UTF8", "S_TEXT/ASS", "S_ASS",
        "S_TEXT/SSA", "S_SSA", "S_TEXT/WEBVTT", "S_WEBVTT"
    ]

    private nonisolated static let imageCodecs: Set<String> = [
        "S_HDMV/PGS", "S_VOBSUB", "S_DVBSUB", "S_HDMV/TEXTST", "S_KATE"
    ]

    /// Fast header-only duration lookup for .mkv / .webm containers (reads first ~512 KB).
    nonisolated static func mkvDuration(url: URL) -> Double? {
        let ext = url.pathExtension.lowercased()
        guard ["mkv", "mk3d", "webm", "mka"].contains(ext),
              let reader = EBMLReader(url: url) else { return nil }
        defer { reader.close() }
        let fileEnd = min(reader.fileSize, 512 * 1024)
        var scale: UInt64 = 1_000_000
        var rawDuration: Double?

        while reader.position < fileEnd, let el = reader.readElementHeader() {
            let contentStart = reader.position
            let contentEnd = el.unknownSize ? fileEnd : min(reader.fileSize, contentStart + el.size)
            switch el.id {
            case 0x18538067, 0x1549A966: // Segment, Info -> step inside
                continue
            case 0x2AD7B1: // TimestampScale
                if let v = reader.readUInt(Int(el.size)) { scale = v }
                reader.seek(to: contentEnd)
            case 0x4489: // Duration (float)
                rawDuration = reader.readFloat(Int(el.size))
                reader.seek(to: contentEnd)
            case 0x1F43B675: // Hit first Cluster: Info is behind us
                if let d = rawDuration {
                    let secs = (d * Double(scale)) / 1_000_000_000.0
                    return secs.isFinite && secs > 0 ? secs : nil
                }
                return nil
            default:
                if el.unknownSize { continue }
                reader.seek(to: contentEnd)
            }
        }
        if let d = rawDuration {
            let secs = (d * Double(scale)) / 1_000_000_000.0
            return secs.isFinite && secs > 0 ? secs : nil
        }
        return nil
    }

    /// Fast header-only discovery of all sidecar & embedded MKV text + image (PGS/VobSub) subtitle tracks.
    nonisolated static func discoverTracks(for videoURL: URL) async -> SubtitleCatalog {
        await Task.detached(priority: .userInitiated) {
            discoverTracksSync(for: videoURL)
        }.value
    }

    private nonisolated static func discoverTracksSync(for videoURL: URL) -> SubtitleCatalog {
        var textTracks: [SubtitleTrackOption] = []
        var imageTracks: [SubtitleTrackOption] = []

        let sidecars = findSidecarFiles(for: videoURL)
        let stem = videoURL.deletingPathExtension().lastPathComponent.lowercased()
        for u in sidecars {
            let ext = u.pathExtension.uppercased()
            let mid = u.deletingPathExtension().lastPathComponent
            let suffix = mid.count > stem.count ? String(mid.dropFirst(stem.count + 1)) : ""
            let lang = normalizeISO(suffix)
            let langLabel = lang.map { LangUtil.displayName($0) } ?? (suffix.isEmpty ? "फाइल" : suffix)
            textTracks.append(SubtitleTrackOption(
                id: "sidecar:\(u.path)",
                title: "\(langLabel) (\(ext))",
                language: lang,
                isImageTrack: false
            ))
        }

        let ext = videoURL.pathExtension.lowercased()
        if ["mkv", "mk3d", "webm"].contains(ext) {
            let mkvTracks = inspectMKVTracks(url: videoURL)
            for t in mkvTracks {
                let langLabel = t.language.map { LangUtil.displayName($0) } ?? "ट्रैक \(t.number)"
                let detail = t.name.isEmpty ? shortCodecLabel(t.codecID) : "\(t.name) · \(shortCodecLabel(t.codecID))"
                let title = "\(langLabel) (\(detail))"
                if textCodecs.contains(t.codecID) {
                    textTracks.append(SubtitleTrackOption(
                        id: "mkv:\(t.number)",
                        title: title,
                        language: t.language,
                        isImageTrack: false
                    ))
                } else if imageCodecs.contains(t.codecID) {
                    imageTracks.append(SubtitleTrackOption(
                        id: "mkv-img:\(t.number)",
                        title: title,
                        language: t.language,
                        isImageTrack: true
                    ))
                }
            }
        }

        return SubtitleCatalog(textTracks: textTracks, imageTracks: imageTracks)
    }

    /// Finds sidecar or embedded text subtitles for `videoURL`. Optionally extracts a specific `trackID`.
    nonisolated static func extract(
        for videoURL: URL,
        preferredLang: String,
        trackID: String? = nil
    ) async -> ExtractedSubtitles? {
        await Task.detached(priority: .userInitiated) {
            let catalog = discoverTracksSync(for: videoURL)

            if let trackID {
                if trackID.hasPrefix("sidecar:") {
                    let path = String(trackID.dropFirst("sidecar:".count))
                    let u = URL(fileURLWithPath: path)
                    if var res = parseSidecarFile(u, videoStem: videoURL.deletingPathExtension().lastPathComponent.lowercased()) {
                        res.availableTracks = catalog.textTracks
                        return res
                    }
                    return nil
                } else if trackID.hasPrefix("mkv:"), let num = UInt64(trackID.dropFirst("mkv:".count)) {
                    if var res = extractMKV(url: videoURL, preferredLang: preferredLang, specificTrackNumber: num) {
                        res.availableTracks = catalog.textTracks
                        return res
                    }
                    return nil
                }
            }

            if var sidecar = findBestSidecar(for: videoURL, preferredLang: preferredLang) {
                sidecar.availableTracks = catalog.textTracks
                return sidecar
            }
            let ext = videoURL.pathExtension.lowercased()
            if ["mkv", "mk3d", "webm"].contains(ext) {
                if var mkv = extractMKV(url: videoURL, preferredLang: preferredLang, specificTrackNumber: nil) {
                    mkv.availableTracks = catalog.textTracks
                    return mkv
                }
            }
            return nil
        }.value
    }

    /// Extracts packet timestamps for an MKV image subtitle track (PGS/VobSub) so OCR cues can snap
    /// directly to packet boundaries (`OCRCore.snapCuesToPackets`).
    nonisolated static func extractMKVImageSubtitlePackets(
        url: URL,
        preferredLang: String,
        specificTrackNumber: UInt64? = nil
    ) async -> (trackNumber: UInt64, language: String?, packets: [SubtitlePacketTime])? {
        let ext = url.pathExtension.lowercased()
        guard ["mkv", "mk3d", "webm"].contains(ext) else { return nil }
        return await Task.detached(priority: .utility) {
            guard let reader = EBMLReader(url: url) else { return nil }
            defer { reader.close() }

            var timestampScale: UInt64 = 1_000_000
            var tracks: [MKVTrack] = []
            var chosen: MKVTrack?
            var clusterTime: UInt64 = 0
            var packets: [SubtitlePacketTime] = []

            while !reader.atEOF, let el = reader.readElementHeader() {
                if Task.isCancelled { return nil }
                let contentStart = reader.position
                let contentEnd = el.unknownSize ? reader.fileSize : min(reader.fileSize, contentStart + el.size)

                switch el.id {
                case 0x18538067, 0x1549A966, 0x1654AE6B:
                    continue
                case 0x2AD7B1:
                    if let v = reader.readUInt(Int(el.size)) { timestampScale = v }
                    reader.seek(to: contentEnd)
                case 0xAE:
                    if let t = parseTrackEntry(reader: reader, end: contentEnd),
                       t.type == 0x11, imageCodecs.contains(t.codecID) {
                        tracks.append(t)
                    }
                    reader.seek(to: contentEnd)
                case 0x1F43B675:
                    if chosen == nil {
                        if let spec = specificTrackNumber {
                            chosen = tracks.first(where: { $0.number == spec })
                        } else {
                            chosen = pickBestTrack(tracks, preferredLang: preferredLang)
                        }
                        if chosen == nil { return nil }
                    }
                    continue
                case 0xE7:
                    if let v = reader.readUInt(Int(el.size)) { clusterTime = v }
                    reader.seek(to: contentEnd)
                case 0xA3:
                    if let track = chosen {
                        readImageSubtitlePacket(
                            reader: reader,
                            blockEnd: contentEnd,
                            trackNumber: track.number,
                            clusterTime: clusterTime,
                            scale: timestampScale,
                            explicitDuration: nil,
                            into: &packets
                        )
                    }
                    reader.seek(to: contentEnd)
                case 0xA0:
                    if let track = chosen {
                        parseImageBlockGroup(
                            reader: reader,
                            groupEnd: contentEnd,
                            trackNumber: track.number,
                            clusterTime: clusterTime,
                            scale: timestampScale,
                            into: &packets
                        )
                    }
                    reader.seek(to: contentEnd)
                default:
                    if el.unknownSize { continue }
                    reader.seek(to: contentEnd)
                }
            }
            guard let track = chosen, !packets.isEmpty else { return nil }
            packets.sort { $0.t < $1.t }
            return (track.number, track.language, packets)
        }.value
    }

    // MARK: - Sidecar (.srt / .vtt / .ass / .ssa)

    private nonisolated static func findSidecarFiles(for videoURL: URL) -> [URL] {
        let dir = videoURL.deletingLastPathComponent()
        let stem = videoURL.deletingPathExtension().lastPathComponent.lowercased()
        let subExts: Set<String> = ["srt", "vtt", "ass", "ssa"]
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        return items.filter { u in
            let ext = u.pathExtension.lowercased()
            guard subExts.contains(ext) else { return false }
            let name = u.deletingPathExtension().lastPathComponent.lowercased()
            return name == stem || name.hasPrefix(stem + ".") || name.hasPrefix(stem + "_")
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private nonisolated static func findBestSidecar(for videoURL: URL, preferredLang: String) -> ExtractedSubtitles? {
        let stem = videoURL.deletingPathExtension().lastPathComponent.lowercased()
        let matches = findSidecarFiles(for: videoURL)
        guard !matches.isEmpty else { return nil }

        let chosen = matches.sorted { a, b in
            scoreSidecar(a, stem: stem, preferredLang: preferredLang) > scoreSidecar(b, stem: stem, preferredLang: preferredLang)
        }.first!

        return parseSidecarFile(chosen, videoStem: stem)
    }

    private nonisolated static func parseSidecarFile(_ chosen: URL, videoStem: String) -> ExtractedSubtitles? {
        guard let data = try? Data(contentsOf: chosen),
              let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .utf16)
                ?? String(data: data, encoding: .isoLatin1) else { return nil }

        let ext = chosen.pathExtension.lowercased()
        let cues: [SubtitleCue]
        if ext == "ass" || ext == "ssa" {
            cues = parseASSFile(text)
        } else {
            cues = parseSRTorVTT(text)
        }
        guard !cues.isEmpty else { return nil }

        let mid = chosen.deletingPathExtension().lastPathComponent
        let suffix = mid.count > videoStem.count ? String(mid.dropFirst(videoStem.count + 1)) : ""
        let lang = normalizeISO(suffix)
        return ExtractedSubtitles(
            trackID: "sidecar:\(chosen.path)",
            language: lang,
            cues: mergeShortCues(cues),
            availableTracks: []
        )
    }

    private nonisolated static func scoreSidecar(_ url: URL, stem: String, preferredLang: String) -> Int {
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        let suffix = name.count > stem.count ? String(name.dropFirst(stem.count + 1)) : ""
        let lang = normalizeISO(suffix) ?? ""
        if LangUtil.same(lang, preferredLang) { return 100 }
        if LangUtil.same(lang, "en") { return 80 }
        if suffix.isEmpty { return 60 }
        return 40
    }

    nonisolated static func parseSRTorVTT(_ raw: String) -> [SubtitleCue] {
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var cues: [SubtitleCue] = []
        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.contains("-->") {
                let parts = line.components(separatedBy: "-->")
                if parts.count >= 2,
                   let start = parseTimestamp(parts[0]),
                   let end = parseTimestamp(parts[1].split(separator: " ").first.map(String.init) ?? parts[1]) {
                    i += 1
                    var body: [String] = []
                    while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                        body.append(lines[i])
                        i += 1
                    }
                    if end > start, let cleaned = SubtitleTextCleaner.cleanSRTorVTT(body.joined(separator: "\n")) {
                        cues.append(SubtitleCue(
                            start: start,
                            end: end,
                            text: cleaned.speechText,
                            displayText: cleaned.displayText,
                            speakable: !cleaned.isTagOnly
                        ))
                    }
                    continue
                }
            }
            i += 1
        }
        return cues.sorted { $0.start < $1.start }
    }

    nonisolated static func parseASSFile(_ raw: String) -> [SubtitleCue] {
        let meta = ASSMetadata.parse(headerText: raw)
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var cues: [SubtitleCue] = []
        for line in lines {
            guard line.hasPrefix("Dialogue:") else { continue }
            let rest = line.dropFirst("Dialogue:".count).trimmingCharacters(in: .whitespaces)
            // Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
            guard let fields = splitCSV(String(rest), maxSplits: 9), fields.count == 10,
                  let start = parseTimestamp(fields[1]),
                  let end = parseTimestamp(fields[2]),
                  end > start else { continue }
            let style = fields[3]
            let rawText = fields[9]
            guard let cleaned = SubtitleTextCleaner.cleanASS(rawText: rawText, style: style, metadata: meta) else {
                continue
            }
            cues.append(SubtitleCue(
                start: start,
                end: end,
                text: cleaned.speechText,
                displayText: cleaned.displayText,
                speakable: !cleaned.isTagOnly
            ))
        }
        return cues.sorted { $0.start < $1.start }
    }

    private nonisolated static func parseTimestamp(_ s: String) -> Double? {
        let trimmed = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = trimmed.split(separator: ":")
        switch parts.count {
        case 3:
            guard let h = Double(parts[0]), let m = Double(parts[1]), let sec = Double(parts[2]) else { return nil }
            return h * 3600 + m * 60 + sec
        case 2:
            guard let m = Double(parts[0]), let sec = Double(parts[1]) else { return nil }
            return m * 60 + sec
        default:
            return nil
        }
    }

    // MARK: - Embedded Matroska (.mkv / .webm) Subtitle Extractor

    private struct MKVTrack {
        var number: UInt64 = 0
        var type: UInt64 = 0
        var codecID: String = ""
        var language: String?
        var name: String = ""
        var zlibCompressed = false
        var assMetadata: ASSMetadata? = nil
    }

    private nonisolated static func inspectMKVTracks(url: URL) -> [MKVTrack] {
        guard let reader = EBMLReader(url: url) else { return [] }
        defer { reader.close() }
        var tracks: [MKVTrack] = []
        while !reader.atEOF, let el = reader.readElementHeader() {
            let contentStart = reader.position
            let contentEnd = el.unknownSize ? reader.fileSize : min(reader.fileSize, contentStart + el.size)
            switch el.id {
            case 0x18538067, 0x1654AE6B: // Segment, Tracks
                continue
            case 0xAE: // TrackEntry
                if let t = parseTrackEntry(reader: reader, end: contentEnd), t.type == 0x11 {
                    tracks.append(t)
                }
                reader.seek(to: contentEnd)
            case 0x1F43B675: // First Cluster -> header tracks are done
                return tracks
            default:
                if el.unknownSize { continue }
                reader.seek(to: contentEnd)
            }
        }
        return tracks
    }

    private nonisolated static func extractMKV(
        url: URL,
        preferredLang: String,
        specificTrackNumber: UInt64?
    ) -> ExtractedSubtitles? {
        guard let reader = EBMLReader(url: url) else { return nil }
        defer { reader.close() }

        var timestampScale: UInt64 = 1_000_000
        var tracks: [MKVTrack] = []
        var chosen: MKVTrack?
        var clusterTime: UInt64 = 0
        var cues: [SubtitleCue] = []

        while !reader.atEOF, let el = reader.readElementHeader() {
            if Task.isCancelled { return nil }
            let contentStart = reader.position
            let contentEnd = el.unknownSize ? reader.fileSize : min(reader.fileSize, contentStart + el.size)

            switch el.id {
            case 0x18538067, 0x1549A966, 0x1654AE6B: // Segment, Info, Tracks
                continue

            case 0x2AD7B1: // TimestampScale
                if let v = reader.readUInt(Int(el.size)) { timestampScale = v }
                reader.seek(to: contentEnd)

            case 0xAE: // TrackEntry
                if let t = parseTrackEntry(reader: reader, end: contentEnd),
                   t.type == 0x11, textCodecs.contains(t.codecID) {
                    tracks.append(t)
                }
                reader.seek(to: contentEnd)

            case 0x1F43B675: // Cluster
                if chosen == nil {
                    if let spec = specificTrackNumber {
                        chosen = tracks.first(where: { $0.number == spec })
                    } else {
                        chosen = pickBestTrack(tracks, preferredLang: preferredLang)
                    }
                    if chosen == nil { return nil } // No text subtitle track -> exit in <1 ms
                }
                continue

            case 0xE7: // Cluster Timestamp
                if let v = reader.readUInt(Int(el.size)) { clusterTime = v }
                reader.seek(to: contentEnd)

            case 0xA3: // SimpleBlock
                if let track = chosen {
                    readSubtitleBlock(
                        reader: reader,
                        blockEnd: contentEnd,
                        track: track,
                        clusterTime: clusterTime,
                        scale: timestampScale,
                        explicitDuration: nil,
                        into: &cues
                    )
                }
                reader.seek(to: contentEnd)

            case 0xA0: // BlockGroup
                if let track = chosen {
                    parseBlockGroup(
                        reader: reader,
                        groupEnd: contentEnd,
                        track: track,
                        clusterTime: clusterTime,
                        scale: timestampScale,
                        into: &cues
                    )
                }
                reader.seek(to: contentEnd)

            default:
                if el.unknownSize { continue }
                reader.seek(to: contentEnd)
            }
        }

        guard let track = chosen, !cues.isEmpty else { return nil }
        cues.sort { $0.start < $1.start }
        for i in 0..<(cues.count - 1) {
            if cues[i].end > cues[i + 1].start && cues[i + 1].start > cues[i].start + 0.25 {
                cues[i].end = cues[i + 1].start
            }
        }
        return ExtractedSubtitles(
            trackID: "mkv:\(track.number)",
            language: track.language,
            cues: mergeShortCues(cues),
            availableTracks: []
        )
    }

    private nonisolated static func parseTrackEntry(reader: EBMLReader, end: UInt64) -> MKVTrack? {
        var t = MKVTrack()
        var lang3: String?
        var langBCP: String?
        var codecPrivateData: Data?
        while reader.position < end, let el = reader.readElementHeader() {
            let cStart = reader.position
            let cEnd = el.unknownSize ? end : min(end, cStart + el.size)
            switch el.id {
            case 0xD7:
                if let v = reader.readUInt(Int(el.size)) { t.number = v }
            case 0x83:
                if let v = reader.readUInt(Int(el.size)) { t.type = v }
            case 0x86:
                t.codecID = reader.readString(Int(el.size)) ?? ""
            case 0x536E:
                t.name = reader.readString(Int(el.size)) ?? ""
            case 0x22B59C:
                lang3 = reader.readString(Int(el.size))
            case 0x22B59D:
                langBCP = reader.readString(Int(el.size))
            case 0x63A2: // CodecPrivate (ASS/SSA script info & styles header)
                if el.size > 0 && el.size <= 262_144 {
                    codecPrivateData = reader.readBytes(Int(el.size))
                }
            case 0x6D80, 0x6240: // ContentEncodings -> ContentEncoding
                continue
            case 0x5034: // ContentCompression
                if el.size == 0 {
                    t.zlibCompressed = true
                } else {
                    continue
                }
            case 0x4254: // ContentCompAlgo (0 = zlib)
                let algo = reader.readUInt(Int(el.size)) ?? 0
                if algo == 0 { t.zlibCompressed = true }
            default:
                break
            }
            reader.seek(to: cEnd)
        }
        t.language = normalizeISO(langBCP) ?? normalizeISO(lang3)
        if (t.codecID.contains("ASS") || t.codecID.contains("SSA")),
           let priv = codecPrivateData,
           let headerStr = String(data: priv, encoding: .utf8) ?? String(data: priv, encoding: .isoLatin1) {
            t.assMetadata = ASSMetadata.parse(headerText: headerStr)
        }
        return t.number > 0 ? t : nil
    }

    private nonisolated static func shortCodecLabel(_ codecID: String) -> String {
        if codecID.contains("ASS") { return "ASS" }
        if codecID.contains("SSA") { return "SSA" }
        if codecID.contains("WEBVTT") { return "VTT" }
        if codecID.contains("UTF8") { return "SRT" }
        if codecID.contains("PGS") { return "PGS" }
        if codecID.contains("VOBSUB") { return "VobSub" }
        if codecID.contains("DVBSUB") { return "DVB" }
        return codecID
    }

    private nonisolated static func pickBestTrack(_ tracks: [MKVTrack], preferredLang: String) -> MKVTrack? {
        guard !tracks.isEmpty else { return nil }
        return tracks.max { a, b in trackScore(a, preferredLang: preferredLang) < trackScore(b, preferredLang: preferredLang) }
    }

    private nonisolated static func trackScore(_ t: MKVTrack, preferredLang: String) -> Int {
        var s = 50
        let lname = t.name.lowercased()
        if lname.contains("sign") || lname.contains("song") { s -= 35 }
        if lname.contains("forced") { s -= 25 }
        if lname.contains("full") || lname.contains("dialogue") { s += 15 }
        if let lang = t.language {
            if LangUtil.same(lang, preferredLang) { s += 100 }
            else if LangUtil.same(lang, "en") { s += 60 }
        }
        return s
    }

    private nonisolated static func parseBlockGroup(
        reader: EBMLReader,
        groupEnd: UInt64,
        track: MKVTrack,
        clusterTime: UInt64,
        scale: UInt64,
        into cues: inout [SubtitleCue]
    ) {
        var blockOffset: UInt64?
        var blockEnd: UInt64 = 0
        var durationTicks: UInt64?

        while reader.position < groupEnd, let el = reader.readElementHeader() {
            let cStart = reader.position
            let cEnd = el.unknownSize ? groupEnd : min(groupEnd, cStart + el.size)
            if el.id == 0xA1 { // Block
                if let trackNum = reader.readVINTValue() {
                    if trackNum != track.number {
                        reader.seek(to: groupEnd)
                        return
                    }
                    blockOffset = cStart
                    blockEnd = cEnd
                }
            } else if el.id == 0x9B { // BlockDuration
                durationTicks = reader.readUInt(Int(el.size))
            }
            reader.seek(to: cEnd)
        }

        if let bStart = blockOffset {
            reader.seek(to: bStart)
            let durSec = durationTicks.map { Double($0) * Double(scale) / 1_000_000_000.0 }
            readSubtitleBlock(
                reader: reader,
                blockEnd: blockEnd,
                track: track,
                clusterTime: clusterTime,
                scale: scale,
                explicitDuration: durSec,
                into: &cues
            )
        }
    }

    private nonisolated static func readSubtitleBlock(
        reader: EBMLReader,
        blockEnd: UInt64,
        track: MKVTrack,
        clusterTime: UInt64,
        scale: UInt64,
        explicitDuration: Double?,
        into cues: inout [SubtitleCue]
    ) {
        guard let trackNum = reader.readVINTValue() else { return }
        guard trackNum == track.number else { return }
        guard reader.position + 3 <= blockEnd,
              let header = reader.readBytes(3) else { return }
        let relTime = Int16(bitPattern: (UInt16(header[0]) << 8) | UInt16(header[1]))
        let flags = header[2]
        let lacing = (flags & 0x06) >> 1
        if lacing != 0 { return }

        let remaining = Int(blockEnd - reader.position)
        guard remaining > 0, remaining < 65_536,
              var payload = reader.readBytes(remaining) else { return }

        if track.zlibCompressed, let inflated = decompressZlib(payload) {
            payload = inflated
        }
        guard let rawStr = String(data: payload, encoding: .utf8) else { return }
        let isASS = track.codecID.contains("ASS") || track.codecID.contains("SSA")

        let cleaned: CleanedSubtitle?
        if isASS {
            let trimmed = rawStr.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
            // Matroska S_TEXT/ASS block format: ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text
            if let fields = splitCSV(trimmed, maxSplits: 8), fields.count == 9 {
                cleaned = SubtitleTextCleaner.cleanASS(rawText: fields[8], style: fields[2], metadata: track.assMetadata)
            } else {
                cleaned = SubtitleTextCleaner.cleanASS(rawText: trimmed, style: nil, metadata: track.assMetadata)
            }
        } else {
            cleaned = SubtitleTextCleaner.cleanSRTorVTT(rawStr)
        }

        guard let item = cleaned, !item.isEmpty else { return }

        let absTicks = max(0, Int64(clusterTime) + Int64(relTime))
        let startSec = Double(absTicks) * Double(scale) / 1_000_000_000.0
        let charLen = max(item.speechText.count, item.displayText.count)
        let dur = max(0.8, min(10.0, explicitDuration ?? max(1.8, Double(charLen) / 14.0)))
        cues.append(SubtitleCue(
            start: startSec,
            end: startSec + dur,
            text: item.speechText,
            displayText: item.displayText,
            speakable: !item.isTagOnly
        ))
    }

    private nonisolated static func parseImageBlockGroup(
        reader: EBMLReader,
        groupEnd: UInt64,
        trackNumber: UInt64,
        clusterTime: UInt64,
        scale: UInt64,
        into packets: inout [SubtitlePacketTime]
    ) {
        var blockOffset: UInt64?
        var blockEnd: UInt64 = 0
        var durationTicks: UInt64?

        while reader.position < groupEnd, let el = reader.readElementHeader() {
            let cStart = reader.position
            let cEnd = el.unknownSize ? groupEnd : min(groupEnd, cStart + el.size)
            if el.id == 0xA1 {
                if let tn = reader.readVINTValue() {
                    if tn != trackNumber {
                        reader.seek(to: groupEnd)
                        return
                    }
                    blockOffset = cStart
                    blockEnd = cEnd
                }
            } else if el.id == 0x9B {
                durationTicks = reader.readUInt(Int(el.size))
            }
            reader.seek(to: cEnd)
        }

        if let bStart = blockOffset {
            reader.seek(to: bStart)
            let durSec = durationTicks.map { Double($0) * Double(scale) / 1_000_000_000.0 }
            readImageSubtitlePacket(
                reader: reader,
                blockEnd: blockEnd,
                trackNumber: trackNumber,
                clusterTime: clusterTime,
                scale: scale,
                explicitDuration: durSec,
                into: &packets
            )
        }
    }

    private nonisolated static func readImageSubtitlePacket(
        reader: EBMLReader,
        blockEnd: UInt64,
        trackNumber: UInt64,
        clusterTime: UInt64,
        scale: UInt64,
        explicitDuration: Double?,
        into packets: inout [SubtitlePacketTime]
    ) {
        guard let tn = reader.readVINTValue(), tn == trackNumber else { return }
        guard reader.position + 3 <= blockEnd,
              let header = reader.readBytes(3) else { return }
        let relTime = Int16(bitPattern: (UInt16(header[0]) << 8) | UInt16(header[1]))
        let remaining = Int(blockEnd - reader.position)
        let absTicks = max(0, Int64(clusterTime) + Int64(relTime))
        let tSec = Double(absTicks) * Double(scale) / 1_000_000_000.0
        packets.append(SubtitlePacketTime(t: tSec, dur: explicitDuration ?? 0, size: max(0, remaining)))
    }

    // MARK: - Helpers

    private nonisolated static func splitCSV(_ s: String, maxSplits: Int) -> [String]? {
        var out: [String] = []
        var cur = s.startIndex
        for _ in 0..<maxSplits {
            guard let comma = s[cur...].firstIndex(of: ",") else { return nil }
            out.append(String(s[cur..<comma]))
            cur = s.index(after: comma)
        }
        out.append(String(s[cur...]))
        return out
    }

    private nonisolated static func mergeShortCues(_ cues: [SubtitleCue]) -> [SubtitleCue] {
        var deduped: [SubtitleCue] = []
        for c in cues {
            if let last = deduped.last,
               last.speakable == c.speakable,
               last.displayText == c.displayText,
               last.text == c.text,
               abs(c.start - last.end) < 0.5 {
                deduped[deduped.count - 1].end = max(last.end, c.end)
                continue
            }
            deduped.append(c)
        }
        return deduped
    }

    private nonisolated static func decompressZlib(_ data: Data) -> Data? {
        let cap = max(4096, data.count * 8)
        var dst = Data(count: cap)
        let written = data.withUnsafeBytes { srcPtr -> Int in
            guard let srcBase = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return dst.withUnsafeMutableBytes { dstPtr -> Int in
                guard let dstBase = dstPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(dstBase, cap, srcBase, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        dst.count = written
        return dst
    }

    nonisolated static func normalizeISO(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let c = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0"))).lowercased()
        guard !c.isEmpty, c != "und", c != "mul", c != "zxx" else { return nil }
        let base = c.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == "." }).first.map(String.init) ?? c
        let map3to2: [String: String] = [
            "eng": "en", "hin": "hi", "jpn": "ja", "chi": "zh", "zho": "zh",
            "spa": "es", "fra": "fr", "fre": "fr", "deu": "de", "ger": "de",
            "rus": "ru", "kor": "ko", "por": "pt", "ita": "it", "ara": "ar",
            "tur": "tr", "ind": "id", "vie": "vi", "tha": "th", "tam": "ta",
            "tel": "te", "ben": "bn", "mar": "mr", "urd": "ur", "guj": "gu",
            "kan": "kn", "mal": "ml", "pan": "pa"
        ]
        if let two = map3to2[base] { return two }
        if base.count == 2 { return base }
        return nil
    }
}

// MARK: - Buffered FileHandle EBML Reader

private final class EBMLReader {
    private let handle: FileHandle
    let fileSize: UInt64
    private var buffer = Data()
    private var bufferStart: UInt64 = 0
    private(set) var position: UInt64 = 0
    private let chunkSize = 65_536

    struct ElementHeader {
        let id: UInt64
        let size: UInt64
        let unknownSize: Bool
    }

    init?(url: URL) {
        guard let h = try? FileHandle(forReadingFrom: url),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let sz = attrs[.size] as? UInt64, sz > 4 else { return nil }
        self.handle = h
        self.fileSize = sz
    }

    var atEOF: Bool { position >= fileSize }

    func close() { try? handle.close() }

    func seek(to offset: UInt64) {
        position = min(offset, fileSize)
    }

    private func readByte() -> UInt8? {
        guard position < fileSize else { return nil }
        if position < bufferStart || position >= bufferStart + UInt64(buffer.count) {
            do {
                try handle.seek(toOffset: position)
                let data = try handle.read(upToCount: chunkSize) ?? Data()
                if data.isEmpty { position = fileSize; return nil }
                buffer = data
                bufferStart = position
            } catch {
                position = fileSize
                return nil
            }
        }
        let idx = buffer.startIndex + Int(position - bufferStart)
        position += 1
        return buffer[idx]
    }

    func readBytes(_ count: Int) -> Data? {
        guard count > 0, position + UInt64(count) <= fileSize else { return nil }
        if position >= bufferStart && position + UInt64(count) <= bufferStart + UInt64(buffer.count) {
            let s = buffer.startIndex + Int(position - bufferStart)
            position += UInt64(count)
            return Data(buffer[s..<(s + count)])
        }
        do {
            try handle.seek(toOffset: position)
            guard let d = try handle.read(upToCount: count), d.count == count else { return nil }
            position += UInt64(count)
            return d
        } catch {
            return nil
        }
    }

    func readElementHeader() -> ElementHeader? {
        guard let b0 = readByte(), b0 != 0 else { return nil }
        let idWidth = b0.leadingZeroBitCount + 1
        guard idWidth <= 4 else { return nil }
        var id = UInt64(b0)
        for _ in 1..<idWidth {
            guard let b = readByte() else { return nil }
            id = (id << 8) | UInt64(b)
        }
        guard let s0 = readByte(), s0 != 0 else { return nil }
        let szWidth = s0.leadingZeroBitCount + 1
        guard szWidth <= 8 else { return nil }
        let mask = UInt8(0xFF >> szWidth)
        var size = UInt64(s0 & mask)
        var allOnes = (s0 & mask) == mask
        for _ in 1..<szWidth {
            guard let b = readByte() else { return nil }
            if b != 0xFF { allOnes = false }
            size = (size << 8) | UInt64(b)
        }
        return ElementHeader(id: id, size: size, unknownSize: allOnes)
    }

    func readVINTValue() -> UInt64? {
        guard let s0 = readByte(), s0 != 0 else { return nil }
        let w = s0.leadingZeroBitCount + 1
        guard w <= 8 else { return nil }
        let mask = UInt8(0xFF >> w)
        var val = UInt64(s0 & mask)
        for _ in 1..<w {
            guard let b = readByte() else { return nil }
            val = (val << 8) | UInt64(b)
        }
        return val
    }

    func readUInt(_ len: Int) -> UInt64? {
        guard len > 0, len <= 8, let d = readBytes(len) else { return nil }
        var v: UInt64 = 0
        for b in d { v = (v << 8) | UInt64(b) }
        return v
    }

    func readFloat(_ len: Int) -> Double? {
        if len == 4, let v = readUInt(4) {
            return Double(Float(bitPattern: UInt32(v)))
        } else if len == 8, let v = readUInt(8) {
            return Double(bitPattern: v)
        }
        return nil
    }

    func readString(_ len: Int) -> String? {
        guard len > 0, len <= 4096, let d = readBytes(len) else { return nil }
        let trimmed = d.prefix { $0 != 0 }
        return String(data: trimmed, encoding: .utf8) ?? String(data: trimmed, encoding: .ascii)
    }
}
