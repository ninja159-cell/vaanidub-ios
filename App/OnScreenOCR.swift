import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UIKit
import Vision
import WebKit

// MARK: - Apple Vision On-Device OCR

enum OCRRecognitionQuality: Sendable {
    case accurate   // Pre-scan (AVAssetImageGenerator / seekable VLC)
    case fast       // Live capture (WKWebView / live VLC)
}

struct VisionOCRResult: Sendable {
    let text: String
    let confidence: Double
    let detectedLanguage: String?
}

enum VisionOCR {
    /// Converts a `CGImage` into a tightly packed 4-bytes-per-pixel RGBA buffer (`premultipliedLast`).
    nonisolated static func extractRGBA(from cgImage: CGImage) -> (bytes: [UInt8], width: Int, height: Int)? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let ok: Bool = bytes.withUnsafeMutableBytes { raw in
            guard let ptr = raw.baseAddress,
                  let ctx = CGContext(
                      data: ptr,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: w * 4,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo.rawValue
                  ) else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (bytes, w, h) : nil
    }

    /// Crops a horizontal band using top-left fractional coordinates (matching `CGImage.cropping(to:)`).
    nonisolated static func cropBand(from cgImage: CGImage, topFraction: Double, heightFraction: Double) -> CGImage? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 16, h > 16 else { return nil }
        let y0 = max(0, min(h - 1, Int((Double(h) * topFraction).rounded(.down))))
        let bh = max(8, min(h - y0, Int((Double(h) * heightFraction).rounded(.up))))
        let rect = CGRect(x: 0, y: y0, width: w, height: bh)
        return cgImage.cropping(to: rect)
    }

    /// Neutralizes known overlay rects (such as our own caption banner or assistant orb) inside an RGBA buffer
    /// using mid-gray (110) which is neither dark outline (<=72) nor bright text (>=165).
    nonisolated static func maskOutRects(_ rects: [CGRect], in rgba: inout [UInt8], width w: Int, height h: Int) {
        guard !rects.isEmpty, w > 0, h > 0, rgba.count >= w * h * 4 else { return }
        for r in rects {
            let x0 = max(0, Int(floor(r.minX)))
            let y0 = max(0, Int(floor(r.minY)))
            let x1 = min(w - 1, Int(ceil(r.maxX)))
            let y1 = min(h - 1, Int(ceil(r.maxY)))
            guard x0 <= x1, y0 <= y1 else { continue }
            for y in y0...y1 {
                let rowOff = y * w
                for x in x0...x1 {
                    let p = (rowOff + x) * 4
                    rgba[p] = 110
                    rgba[p + 1] = 110
                    rgba[p + 2] = 110
                    rgba[p + 3] = 255
                }
            }
        }
    }

    /// Creates an RGBA `CGImage` from a cropped region of an RGBA buffer (used as fallback if mask loses thin strokes).
    nonisolated static func cropRGBAToCGImage(_ rgba: [UInt8], width w: Int, height h: Int, rect: OCRRect, pad: Int = 10) -> CGImage? {
        let x0 = max(0, rect.x - pad)
        let y0 = max(0, rect.y - pad)
        let x1 = min(w - 1, rect.x + rect.w - 1 + pad)
        let y1 = min(h - 1, rect.y + rect.h - 1 + pad)
        let cw = x1 - x0 + 1
        let ch = y1 - y0 + 1
        guard cw >= 8, ch >= 8 else { return nil }
        var out = [UInt8](repeating: 0, count: cw * ch * 4)
        for y in 0..<ch {
            let srcStart = ((y0 + y) * w + x0) * 4
            let dstStart = (y * cw) * 4
            out.replaceSubrange(dstStart..<(dstStart + cw * 4), with: rgba[srcStart..<(srcStart + cw * 4)])
        }
        let data = Data(out)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: cw,
            height: ch,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: cw * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// Runs `VNRecognizeTextRequest` on-device and cleans the result with `OCRCore.cleanOcrText`.
    nonisolated static func recognize(
        cgImage: CGImage,
        language: OCRLanguageOption,
        detectedLanguage: String? = nil,
        quality: OCRRecognitionQuality
    ) -> VisionOCRResult? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = (quality == .accurate) ? .accurate : .fast
        request.usesLanguageCorrection = true

        let desired = language.visionLanguages(detected: detectedLanguage)
        var supported = (try? request.supportedRecognitionLanguages()) ?? []

        // Fast recognition supports fewer non-Latin scripts on some iOS devices; auto-upgrade to accurate if needed.
        if quality == .fast {
            let primary = desired.first ?? "en-US"
            let primarySupported = matchLanguage(primary, in: supported) != nil
            let wantsNonLatin: Bool = (language == .hi || language == .ja || language == .zh || language == .ko || language == .ru)
            if !primarySupported || (wantsNonLatin && !primarySupported) {
                request.recognitionLevel = .accurate
                supported = (try? request.supportedRecognitionLanguages()) ?? supported
            }
        }

        if !supported.isEmpty {
            var resolved: [String] = []
            for code in desired {
                if let match = matchLanguage(code, in: supported), !resolved.contains(match) {
                    resolved.append(match)
                }
            }
            if !resolved.isEmpty {
                request.recognitionLanguages = resolved
            }
        }

        if language == .auto {
            request.automaticallyDetectsLanguage = true
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        let observations: [VNRecognizedTextObservation] = request.results ?? []
        guard !observations.isEmpty else { return nil }

        let imgW = Double(cgImage.width)
        let imgH = Double(cgImage.height)
        var boxLines: [OCRBoxLine] = []
        var confSum = 0.0
        var confCount = 0

        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let raw = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            let bb = obs.boundingBox
            // Vision uses bottom-left normalized coordinates; flip Y to top-left pixel coordinates.
            let x = Double(bb.origin.x) * imgW
            let y = (1.0 - Double(bb.origin.y) - Double(bb.size.height)) * imgH
            let w = Double(bb.size.width) * imgW
            let h = Double(bb.size.height) * imgH
            boxLines.append(OCRBoxLine(text: raw, x: x, y: y, w: w, h: h, words: nil))
            confSum += Double(top.confidence)
            confCount += 1
        }

        guard !boxLines.isEmpty else { return nil }
        let cleaned = OCRCore.cleanOcrText(boxLines)
        guard !cleaned.isEmpty, OCRCore.isPlausibleSubtitle(cleaned, lang: language.plausibilityCode) else {
            return nil
        }
        let avgConf = confCount > 0 ? (confSum / Double(confCount)) : 0.8
        let inferred = inferLanguage(from: cleaned, option: language)
        return VisionOCRResult(text: cleaned, confidence: avgConf, detectedLanguage: inferred)
    }

    private nonisolated static func matchLanguage(_ code: String, in supported: [String]) -> String? {
        if let exact = supported.first(where: { $0.caseInsensitiveCompare(code) == .orderedSame }) {
            return exact
        }
        let base = LangUtil.base(code)
        guard !base.isEmpty else { return nil }
        return supported.first(where: { LangUtil.base($0) == base })
    }

    private nonisolated static func inferLanguage(from text: String, option: OCRLanguageOption) -> String? {
        if option != .auto { return option.rawValue }
        return LangUtil.infer(fromText: text, fallback: "en")
    }
}

// MARK: - Per-File OCR Cache in Application Support (hash + mtime)

struct CachedOCRResult: Codable, Sendable {
    var version: Int
    var ocrLanguage: String
    var detectedLanguage: String?
    var duration: Double
    var complete: Bool
    var cues: [OCRCue]
}

enum OCRCache {
    private nonisolated static let cacheVersion = 1

    private nonisolated static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ocr-cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        var u = base
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? u.setResourceValues(values)
        return base
    }

    /// Computes a fast collision-resistant key from file content samples (head/mid/tail 64 KB), size, mtime, and OCR language.
    nonisolated static func fileFingerprint(for url: URL, ocrLanguage: OCRLanguageOption) -> String? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path) else { return nil }
        let fileSize = (attrs[.size] as? UInt64) ?? UInt64((attrs[.size] as? Int64) ?? 0)
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0

        var hasher = SHA256()
        let meta = "v\(cacheVersion)|\(ocrLanguage.rawValue)|\(fileSize)|\(Int64(mtime.rounded()))|"
        hasher.update(data: Data(meta.utf8))

        if let fh = try? FileHandle(forReadingFrom: url) {
            defer { try? fh.close() }
            let sampleLen = 65_536
            let offsets: [UInt64]
            if fileSize <= UInt64(sampleLen * 3) {
                offsets = [0]
            } else {
                offsets = [0, fileSize / 2, fileSize - UInt64(sampleLen)]
            }
            for off in offsets {
                if (try? fh.seek(toOffset: off)) != nil,
                   let chunk = try? fh.read(upToCount: sampleLen),
                   !chunk.isEmpty {
                    hasher.update(data: chunk)
                }
            }
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func load(url: URL, ocrLanguage: OCRLanguageOption) -> CachedOCRResult? {
        guard let key = fileFingerprint(for: url, ocrLanguage: ocrLanguage) else { return nil }
        let file = directory.appendingPathComponent(key + ".json")
        guard let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode(CachedOCRResult.self, from: data),
              decoded.version == cacheVersion,
              !decoded.cues.isEmpty else { return nil }
        return decoded
    }

    nonisolated static func save(
        url: URL,
        ocrLanguage: OCRLanguageOption,
        detectedLanguage: String?,
        duration: Double,
        complete: Bool,
        cues: [OCRCue]
    ) {
        guard !cues.isEmpty, let key = fileFingerprint(for: url, ocrLanguage: ocrLanguage) else { return }
        let payload = CachedOCRResult(
            version: cacheVersion,
            ocrLanguage: ocrLanguage.rawValue,
            detectedLanguage: detectedLanguage,
            duration: duration,
            complete: complete,
            cues: cues
        )
        let file = directory.appendingPathComponent(key + ".json")
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: file, options: .atomic)
        }
    }
}

// MARK: - Playhead Anchor for Ahead-of-Playback Pre-Scan

actor OCRScanAnchor {
    private var playhead: Double = 0
    private var seekRequest: Double?

    func updatePlayhead(_ t: Double) {
        playhead = max(0, t)
    }

    func requestSeek(_ t: Double) {
        let clamped = max(0, t)
        playhead = clamped
        seekRequest = clamped
    }

    func consumeSeekRequest() -> Double? {
        let r = seekRequest
        seekRequest = nil
        return r
    }

    func currentPlayhead() -> Double {
        playhead
    }
}

// MARK: - Local Asset Ahead-of-Playback Pre-Scanner (AVAssetImageGenerator)

enum LocalAssetOCRScanner {
    /// Quickly probes sample frames from a local AVFoundation-readable video to detect burned-in subtitles.
    nonisolated static func probe(
        url: URL,
        ocrLanguage: OCRLanguageOption,
        detectedLanguage: String? = nil
    ) async -> Bool {
        if let cached = OCRCache.load(url: url, ocrLanguage: ocrLanguage), !cached.cues.isEmpty {
            return true
        }
        return await Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: url)
            guard let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty else {
                return false
            }
            let rawDur = (try? await asset.load(.duration).seconds) ?? 0
            guard rawDur.isFinite, rawDur > 0.4 else { return false }

            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero
            gen.maximumSize = CGSize(width: 960, height: 540)

            let sampleTimes = buildProbeTimes(duration: rawDur)
            var hits = 0
            var lastText = ""

            for sec in sampleTimes {
                if Task.isCancelled { return false }
                let cm = CMTime(seconds: sec, preferredTimescale: 600)
                guard let (cg, _) = try? await gen.image(at: cm) else { continue }
                guard let band = VisionOCR.cropBand(from: cg, topFraction: 0.70, heightFraction: 0.30),
                      let (rgba, bw, bh) = VisionOCR.extractRGBA(from: band) else { continue }
                var mask = OCRCore.buildTextMask(rgba: rgba, width: bw, height: bh, frameHeight: cg.height, mode: .outlined)
                OCRCore.cleanMaskRows(&mask, minRowPixels: max(6, bw / 130), minLineH: max(6, bh / 35))
                guard mask.count >= max(32, (bw * bh) / 4200),
                      let ocrImg = OCRCore.maskToOcrCGImage(mask, rgba: rgba) else { continue }

                if let res = VisionOCR.recognize(
                    cgImage: ocrImg,
                    language: ocrLanguage,
                    detectedLanguage: detectedLanguage,
                    quality: .accurate
                ) {
                    let words = res.text.split(whereSeparator: { $0.isWhitespace }).count
                    if words >= 2 || OCRCore.containsCJK(res.text) {
                        if lastText.isEmpty || OCRCore.textSimilarity(res.text, lastText) < 0.72 {
                            hits += 1
                            lastText = res.text
                        } else if rawDur < 25.0 {
                            hits += 1
                        }
                        if hits >= 2 || (rawDur < 18.0 && hits >= 1) {
                            return true
                        }
                    }
                }
            }
            return hits >= 1 && rawDur < 25.0
        }.value
    }

    nonisolated private static func buildProbeTimes(duration: Double) -> [Double] {
        let cap = min(duration - 0.2, 120.0)
        guard cap > 0.3 else { return [max(0, duration * 0.5)] }
        if cap <= 20.0 {
            var out: [Double] = []
            var t = min(0.8, cap * 0.1)
            let step = max(0.8, cap / 12.0)
            while t < cap {
                out.append(t)
                t += step
            }
            return out
        }
        let anchors: [Double] = [1.5, 3.0, 5.5, 8.5, 12.0, 17.0, 24.0, 34.0, 48.0, 65.0, 85.0, 108.0]
        return anchors.filter { $0 < cap }
    }

    /// Ahead-of-playback pre-scan at ~4.5 fps (`dt = 0.22`), zero tolerance, 960 px wide, checking
    /// both bottom (~30%) and top (~20%) bands using mask + signature + `OCRCueTracker`.
    nonisolated static func scan(
        url: URL,
        duration providedDuration: Double,
        startTime: Double,
        ocrLanguage: OCRLanguageOption,
        detectedLanguage initialLang: String?,
        anchor: OCRScanAnchor,
        onProgress: @escaping @Sendable ([OCRCue], Double, String?) async -> Void
    ) async -> (cues: [OCRCue], detectedLanguage: String?, completedFull: Bool) {
        await Task.detached(priority: .userInitiated) { () async -> (cues: [OCRCue], detectedLanguage: String?, completedFull: Bool) in
            let asset = AVURLAsset(url: url)
            let loadedDur = (try? await asset.load(.duration).seconds) ?? providedDuration
            let duration = (loadedDur.isFinite && loadedDur > 0) ? loadedDur : providedDuration
            guard duration > 0.1 else { return ([OCRCue](), initialLang, false) }

            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero
            gen.maximumSize = CGSize(width: 960, height: 540)

            let step: Double = 0.22 // ~4.5 fps
            var t = max(0, min(duration - 0.05, startTime))
            var scannedFullFromZero = (t <= 1.0)
            var detectedLang = initialLang

            let bottomTracker = OCRCueTracker(minDur: 0.3, maxDur: 10.0, mergeSim: 0.72, sigThreshold: 0.16, isTopBand: false)
            let topTracker = OCRCueTracker(minDur: 0.3, maxDur: 10.0, mergeSim: 0.72, sigThreshold: 0.16, isTopBand: true)
            var emittedBottomCount = 0
            var emittedTopCount = 0

            var lastReportT = t
            var frameIndex = 0

            while t <= duration {
                if Task.isCancelled {
                    return (OCRCore.mergeBandCues(bottom: bottomTracker.cues, top: topTracker.cues), detectedLang, false)
                }

                // Honor user seek jumps immediately so scanning stays ahead of the new playhead.
                if let seekT = await anchor.consumeSeekRequest() {
                    if seekT > t + 3.0 || seekT < startTime - 2.0 {
                        bottomTracker.flush(tEnd: t)
                        topTracker.flush(tEnd: t)
                        bottomTracker.reset()
                        topTracker.reset()
                        emittedBottomCount = 0
                        emittedTopCount = 0
                        t = max(0, min(duration - 0.05, seekT - 0.8))
                        scannedFullFromZero = false
                        lastReportT = t
                    }
                }

                let cm = CMTime(seconds: t, preferredTimescale: 600)
                if let (cg, actualCM) = try? await gen.image(at: cm) {
                    let frameT = actualCM.seconds.isFinite ? actualCM.seconds : t
                    let frameH = cg.height

                    // 1. Bottom ~30% band
                    if let bottomBand = VisionOCR.cropBand(from: cg, topFraction: 0.70, heightFraction: 0.30),
                       let (rgba, bw, bh) = VisionOCR.extractRGBA(from: bottomBand) {
                        let langHit = processBand(
                            rgba: rgba,
                            width: bw,
                            height: bh,
                            fullFrameHeight: frameH,
                            timestamp: frameT,
                            tracker: bottomTracker,
                            ocrLanguage: ocrLanguage,
                            detectedLanguage: detectedLang,
                            quality: .accurate
                        )
                        if detectedLang == nil, let l = langHit { detectedLang = l }
                    }

                    // 2. Top ~20% band (checked every 2nd frame for efficiency when bottom band is quiet or changing)
                    if frameIndex % 2 == 0,
                       let topBand = VisionOCR.cropBand(from: cg, topFraction: 0.0, heightFraction: 0.20),
                       let (rgbaTop, tw, th) = VisionOCR.extractRGBA(from: topBand) {
                        let langHit = processBand(
                            rgba: rgbaTop,
                            width: tw,
                            height: th,
                            fullFrameHeight: frameH,
                            timestamp: frameT,
                            tracker: topTracker,
                            ocrLanguage: ocrLanguage,
                            detectedLanguage: detectedLang,
                            quality: .accurate
                        )
                        if detectedLang == nil, let l = langHit { detectedLang = l }
                    }
                }

                var pendingCues: [OCRCue] = []
                if bottomTracker.cues.count > emittedBottomCount {
                    pendingCues.append(contentsOf: bottomTracker.cues[emittedBottomCount..<bottomTracker.cues.count])
                    emittedBottomCount = bottomTracker.cues.count
                }
                if topTracker.cues.count > emittedTopCount {
                    let newTops = Array(topTracker.cues[emittedTopCount..<topTracker.cues.count])
                    emittedTopCount = topTracker.cues.count
                    let existingBottom = bottomTracker.cues
                    for tc in newTops {
                        let overlaps = existingBottom.contains { b in b.start < tc.end - 0.1 && tc.start < b.end - 0.1 }
                        if !overlaps && !bottomTracker.hasActiveCue {
                            pendingCues.append(tc)
                        }
                    }
                }

                let safeT = bottomTracker.safeUntil(scannedT: t)
                if !pendingCues.isEmpty || (t - lastReportT >= 1.2) {
                    let batch = pendingCues.sorted { $0.start < $1.start }
                    lastReportT = t
                    await onProgress(batch, safeT, detectedLang)
                }

                // Pace gently once > 75 s ahead of playhead so battery & thermal stay comfortable
                let playhead = await anchor.currentPlayhead()
                if t > playhead + 75.0 {
                    try? await Task.sleep(nanoseconds: 12_000_000)
                } else if frameIndex % 6 == 0 {
                    await Task.yield()
                }

                t += step
                frameIndex += 1
            }

            bottomTracker.flush(tEnd: duration)
            topTracker.flush(tEnd: duration)

            var tailCues: [OCRCue] = []
            if bottomTracker.cues.count > emittedBottomCount {
                tailCues.append(contentsOf: bottomTracker.cues[emittedBottomCount..<bottomTracker.cues.count])
            }
            if topTracker.cues.count > emittedTopCount {
                let newTops = Array(topTracker.cues[emittedTopCount..<topTracker.cues.count])
                let existingBottom = bottomTracker.cues
                for tc in newTops {
                    let overlaps = existingBottom.contains { b in b.start < tc.end - 0.1 && tc.start < b.end - 0.1 }
                    if !overlaps { tailCues.append(tc) }
                }
            }
            if !tailCues.isEmpty {
                await onProgress(tailCues.sorted { $0.start < $1.start }, duration + 1.0, detectedLang)
            } else {
                await onProgress([], duration + 1.0, detectedLang)
            }

            let merged = OCRCore.mergeBandCues(bottom: bottomTracker.cues, top: topTracker.cues)
            if scannedFullFromZero && !merged.isEmpty {
                OCRCache.save(
                    url: url,
                    ocrLanguage: ocrLanguage,
                    detectedLanguage: detectedLang,
                    duration: duration,
                    complete: true,
                    cues: merged
                )
            }
            return (merged, detectedLang, scannedFullFromZero)
        }.value
    }

    nonisolated static func processBand(
        rgba: [UInt8],
        width bw: Int,
        height bh: Int,
        fullFrameHeight: Int,
        timestamp t: Double,
        tracker: OCRCueTracker,
        ocrLanguage: OCRLanguageOption,
        detectedLanguage: String?,
        quality: OCRRecognitionQuality
    ) -> String? {
        var mask = OCRCore.buildTextMask(rgba: rgba, width: bw, height: bh, frameHeight: fullFrameHeight, mode: .outlined)
        OCRCore.cleanMaskRows(&mask, minRowPixels: max(6, bw / 130), minLineH: max(6, bh / 35))

        let minPixels = max(28, (bw * bh) / 4500)
        guard mask.count >= minPixels else {
            tracker.gap(at: t)
            return nil
        }

        let sig = OCRCore.maskSignature(mask, cell: 8)
        if tracker.sameAsCurrent(sig) {
            tracker.extend(at: t, sig: sig)
            return nil
        }
        if tracker.sameAsJunk(sig) {
            tracker.gap(at: t, junkSig: sig)
            return nil
        }

        var result: VisionOCRResult?
        if let ocrImg = OCRCore.maskToOcrCGImage(mask, rgba: rgba) {
            result = VisionOCR.recognize(
                cgImage: ocrImg,
                language: ocrLanguage,
                detectedLanguage: detectedLanguage,
                quality: quality
            )
        }
        // Fallback to raw bbox crop if outlined mask dropped faint strokes
        if result == nil, let bb = mask.bbox,
           let rawCrop = VisionOCR.cropRGBAToCGImage(rgba, width: bw, height: bh, rect: bb, pad: 12) {
            result = VisionOCR.recognize(
                cgImage: rawCrop,
                language: ocrLanguage,
                detectedLanguage: detectedLanguage,
                quality: quality
            )
        }

        if let res = result {
            tracker.text(at: t, text: res.text, sig: sig, confidence: max(0.2, res.confidence))
            return res.detectedLanguage
        } else {
            tracker.gap(at: t, junkSig: sig)
            return nil
        }
    }
}

// MARK: - Live Frame OCR Emitter (~3 fps for WKWebView and VLC live fallback)

actor LiveOCREmitter {
    private struct BandState {
        var lastSig: [UInt16]?
        var lastText: String = ""
        var staticSince: Double?
        var junkSig: [UInt16]?
    }

    private var bottom = BandState()
    private var top = BandState()
    private var staticJunkTexts: Set<String> = []
    private var recentEmitted: [(text: String, at: Double)] = []
    private var frameCounter = 0

    func reset() {
        bottom = BandState()
        top = BandState()
        recentEmitted.removeAll()
        frameCounter = 0
    }

    /// Processes a full video frame (e.g. VLC snapshot) checking bottom 30% and top 20% bands.
    func processFullFrame(
        _ cgImage: CGImage,
        at t: Double,
        ocrLanguage: OCRLanguageOption,
        detectedLanguage: String?,
        quality: OCRRecognitionQuality = .fast
    ) -> (cue: OCRCue?, detectedLanguage: String?) {
        frameCounter += 1
        let frameH = cgImage.height

        if let bottomBand = VisionOCR.cropBand(from: cgImage, topFraction: 0.70, heightFraction: 0.30) {
            let res = processBandImage(
                bottomBand,
                fullFrameHeight: frameH,
                at: t,
                isTop: false,
                ocrLanguage: ocrLanguage,
                detectedLanguage: detectedLanguage,
                quality: quality,
                excludedRects: []
            )
            if res.cue != nil || !bottom.lastText.isEmpty {
                return res
            }
        }

        if frameCounter % 2 == 0,
           let topBand = VisionOCR.cropBand(from: cgImage, topFraction: 0.0, heightFraction: 0.20) {
            return processBandImage(
                topBand,
                fullFrameHeight: frameH,
                at: t,
                isTop: true,
                ocrLanguage: ocrLanguage,
                detectedLanguage: detectedLanguage,
                quality: quality,
                excludedRects: []
            )
        }
        return (nil, nil)
    }

    /// Processes a pre-cropped band image (e.g. from `WKWebView.takeSnapshot(with:)`) with optional excluded overlay rects.
    func processBandImage(
        _ bandImage: CGImage,
        fullFrameHeight: Int,
        at t: Double,
        isTop: Bool,
        ocrLanguage: OCRLanguageOption,
        detectedLanguage: String?,
        quality: OCRRecognitionQuality = .fast,
        excludedRects: [CGRect] = []
    ) -> (cue: OCRCue?, detectedLanguage: String?) {
        guard let extracted = VisionOCR.extractRGBA(from: bandImage) else {
            return (nil, nil)
        }
        var rgba = extracted.bytes
        let bw = extracted.width
        let bh = extracted.height
        if !excludedRects.isEmpty {
            VisionOCR.maskOutRects(excludedRects, in: &rgba, width: bw, height: bh)
        }

        var mask = OCRCore.buildTextMask(rgba: rgba, width: bw, height: bh, frameHeight: fullFrameHeight, mode: .outlined)
        OCRCore.cleanMaskRows(&mask, minRowPixels: max(6, bw / 130), minLineH: max(6, bh / 35))

        let minPixels = max(28, (bw * bh) / 4500)
        var state = isTop ? top : bottom
        defer {
            if isTop { top = state } else { bottom = state }
        }

        guard mask.count >= minPixels else {
            state.lastSig = nil
            state.lastText = ""
            state.staticSince = nil
            state.junkSig = nil
            return (nil, nil)
        }

        let sig = OCRCore.maskSignature(mask, cell: 8)
        if let prevSig = state.lastSig, OCRCore.sigDiff(sig, prevSig) < 0.16 {
            if let since = state.staticSince, t - since > 10.0, !state.lastText.isEmpty {
                let norm = OCRCore.normForCompare(state.lastText)
                if !norm.isEmpty { staticJunkTexts.insert(norm) }
            }
            return (nil, nil)
        }
        if let jSig = state.junkSig, OCRCore.sigDiff(sig, jSig) < 0.16 {
            return (nil, nil)
        }

        var ocrRes: VisionOCRResult?
        if let ocrImg = OCRCore.maskToOcrCGImage(mask, rgba: rgba) {
            ocrRes = VisionOCR.recognize(
                cgImage: ocrImg,
                language: ocrLanguage,
                detectedLanguage: detectedLanguage,
                quality: quality
            )
        }
        if ocrRes == nil, let bb = mask.bbox,
           let rawCrop = VisionOCR.cropRGBAToCGImage(rgba, width: bw, height: bh, rect: bb, pad: 12) {
            ocrRes = VisionOCR.recognize(
                cgImage: rawCrop,
                language: ocrLanguage,
                detectedLanguage: detectedLanguage,
                quality: quality
            )
        }

        guard let res = ocrRes else {
            state.junkSig = sig
            state.lastSig = nil
            state.lastText = ""
            state.staticSince = nil
            return (nil, nil)
        }

        // Top band must have at least 2 words (unless CJK) to reject channel bugs / logos
        if isTop {
            let wordCount = res.text.split(whereSeparator: { $0.isWhitespace }).count
            if wordCount < 2 && !OCRCore.containsCJK(res.text) {
                state.junkSig = sig
                return (nil, nil)
            }
        }

        let norm = OCRCore.normForCompare(res.text)
        if !norm.isEmpty && staticJunkTexts.contains(norm) {
            state.junkSig = sig
            return (nil, nil)
        }

        state.junkSig = nil
        state.lastSig = sig

        if !state.lastText.isEmpty && OCRCore.textSimilarity(res.text, state.lastText) >= 0.72 {
            if let since = state.staticSince, t - since > 10.0, !norm.isEmpty {
                staticJunkTexts.insert(norm)
            }
            return (nil, res.detectedLanguage)
        }

        state.lastText = res.text
        state.staticSince = t

        // Avoid re-speaking a line that just appeared moments ago due to a brief flicker
        recentEmitted = recentEmitted.filter { abs(t - $0.at) < 3.0 }
        if recentEmitted.contains(where: { OCRCore.textSimilarity($0.text, res.text) >= 0.78 }) {
            return (nil, res.detectedLanguage)
        }
        recentEmitted.append((res.text, t))

        let estDur = max(2.0, Double(res.text.count) / 13.0)
        let cue = OCRCue(start: t, end: t + estDur, text: res.text, isTop: isTop)
        return (cue, res.detectedLanguage)
    }
}

// MARK: - WKWebView Video Rect Snapshot Helper

@MainActor
enum WebViewOCRSampler {
    struct BandSnapshot {
        let cgImage: CGImage
        let bandRectInWebView: CGRect
        let fullVideoHeightPixels: Int
    }

    /// Captures a horizontal band of the `<video>` element inside a `WKWebView` using `takeSnapshot(with:)`.
    static func captureBand(
        webView: WKWebView,
        videoRect: CGRect,
        topFraction: Double,
        heightFraction: Double
    ) async -> BandSnapshot? {
        guard videoRect.width >= 80, videoRect.height >= 60 else { return nil }
        let rawBand = CGRect(
            x: videoRect.minX,
            y: videoRect.minY + videoRect.height * CGFloat(topFraction),
            width: videoRect.width,
            height: videoRect.height * CGFloat(heightFraction)
        )
        let clamped = rawBand.intersection(webView.bounds)
        guard !clamped.isNull, clamped.width >= 60, clamped.height >= 20 else { return nil }

        let config = WKSnapshotConfiguration()
        config.rect = clamped
        let targetWidth = min(960, max(280, Int((Double(clamped.width) * 2.0).rounded())))
        config.snapshotWidth = NSNumber(value: targetWidth)
        config.afterScreenUpdates = false

        guard let uiImage = try? await webView.takeSnapshot(configuration: config),
              let cg = uiImage.cgImage else {
            return nil
        }
        let scaleY = Double(cg.height) / max(1.0, Double(clamped.height))
        let fullVideoH = max(cg.height, Int((Double(videoRect.height) * scaleY).rounded()))
        return BandSnapshot(cgImage: cg, bandRectInWebView: clamped, fullVideoHeightPixels: fullVideoH)
    }

    /// Maps WebView-coordinate overlay frames (e.g. `#vd-fs-caption`, `#vd-panel`) into pixel rects
    /// inside a captured band `CGImage` so OCR masks them out and never reads our own UI.
    nonisolated static func mapOverlayRects(
        _ overlayRectsInWebView: [CGRect],
        bandRectInWebView: CGRect,
        imageWidth: Int,
        imageHeight: Int
    ) -> [CGRect] {
        guard !overlayRectsInWebView.isEmpty,
              bandRectInWebView.width > 0,
              bandRectInWebView.height > 0 else { return [] }
        let sx = Double(imageWidth) / Double(bandRectInWebView.width)
        let sy = Double(imageHeight) / Double(bandRectInWebView.height)
        var out: [CGRect] = []
        for ov in overlayRectsInWebView {
            let inter = ov.intersection(bandRectInWebView)
            if inter.isNull || inter.width <= 0 || inter.height <= 0 { continue }
            let pxRect = CGRect(
                x: (Double(inter.minX - bandRectInWebView.minX)) * sx,
                y: (Double(inter.minY - bandRectInWebView.minY)) * sy,
                width: Double(inter.width) * sx,
                height: Double(inter.height) * sy
            )
            out.append(pxRect)
        }
        return out
    }
}
