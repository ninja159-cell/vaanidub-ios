import AVFoundation

enum VDError: LocalizedError {
    case noAudio
    case readFailed(String)
    case model(String)
    case translation(String)

    var errorDescription: String? {
        switch self {
        case .noAudio: return "इस वीडियो में आवाज़ (audio) नहीं मिली।"
        case .readFailed(let s): return "वीडियो पढ़ नहीं पाया: \(s)"
        case .model(let s): return "आवाज़ पहचानने वाला मॉडल: \(s)"
        case .translation(let s): return "अनुवाद: \(s)"
        }
    }
}

enum AudioExtractor {
    static let sampleRate = 16_000

    /// Decodes the first audio track of a video/audio file into 16 kHz mono Float32 samples.
    static func extract16kMono(url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else { throw VDError.noAudio }
        return try await Task.detached(priority: .userInitiated) {
            let reader = try AVAssetReader(asset: asset)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw VDError.readFailed("audio output") }
            reader.add(output)
            guard reader.startReading() else {
                throw VDError.readFailed(reader.error?.localizedDescription ?? "start")
            }
            var samples: [Float] = []
            while let buffer = output.copyNextSampleBuffer() {
                guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
                let length = CMBlockBufferGetDataLength(block)
                let count = length / MemoryLayout<Float>.size
                if count == 0 { continue }
                var chunk = [Float](repeating: 0, count: count)
                let status = chunk.withUnsafeMutableBytes { raw -> OSStatus in
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size,
                                               destination: raw.baseAddress!)
                }
                if status == kCMBlockBufferNoErr { samples.append(contentsOf: chunk) }
            }
            if reader.status == .failed {
                throw VDError.readFailed(reader.error?.localizedDescription ?? "decode")
            }
            if samples.isEmpty { throw VDError.noAudio }
            return samples
        }.value
    }

    /// Index near `target` (looking back up to `window` samples) where the audio is quietest,
    /// so chunks are cut between words, not in the middle of one.
    static func quietCut(_ s: [Float], near target: Int, window: Int = 2 * sampleRate) -> Int {
        let frame = 400 // 25 ms
        let lo = max(frame, target - window)
        var best = target, bestE = Float.greatestFiniteMagnitude
        var i = lo
        while i + frame <= min(target, s.count) {
            var e: Float = 0
            for j in i..<(i + frame) { e += s[j] * s[j] }
            if e < bestE { bestE = e; best = i + frame / 2 }
            i += frame / 2
        }
        return min(best, s.count)
    }

    /// Median pitch (Hz) of a stretch of 16 kHz audio, or nil when it is not voiced
    /// (used by the "किरदार के हिसाब से" mode to tell deep/young men, women and girls apart).
    static func medianPitch(_ s: [Float], from a: Int, to b: Int) -> Double? {
        let sr = Double(sampleRate)
        let frame = 1024, hop = 512
        let minLag = Int(sr / 400), maxLag = Int(sr / 70)
        var f0s: [Double] = []
        var i = max(0, a)
        let end = min(b, s.count)
        while i + frame + maxLag < end {
            var energy: Float = 0
            for j in i..<(i + frame) { energy += s[j] * s[j] }
            if energy / Float(frame) > 1e-4 {
                var bestLag = 0
                var bestR: Float = 0
                var r0: Float = 0
                for j in i..<(i + frame) { r0 += s[j] * s[j] }
                for lag in stride(from: minLag, through: maxLag, by: 1) {
                    var r: Float = 0
                    for j in i..<(i + frame) { r += s[j] * s[j + lag] }
                    if r > bestR { bestR = r; bestLag = lag }
                }
                if bestLag > 0 && r0 > 0 && bestR / r0 > 0.45 { f0s.append(sr / Double(bestLag)) }
            }
            i += hop * 4 // a sample every ~128 ms is plenty
        }
        guard f0s.count >= 3 else { return nil }
        f0s.sort()
        return f0s[f0s.count / 2]
    }
}
