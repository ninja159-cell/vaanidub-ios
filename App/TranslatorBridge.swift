import Foundation
import SwiftUI
import Translation

/// Apple's on-device Translation framework only hands out a TranslationSession inside
/// `.translationTask { session in … }` on a visible view. This bridge keeps that closure alive
/// and feeds it batches of text from anywhere in the app.
@MainActor
final class TranslatorBridge: ObservableObject {
    struct Job {
        let texts: [String]
        let reply: CheckedContinuation<[String], Error>
    }

    @Published var configuration: TranslationSession.Configuration?
    private(set) var stream: AsyncStream<Job>?
    private var continuation: AsyncStream<Job>.Continuation?
    private var pair: (String, String)?

    /// Prepare a session for source -> target. Returns false when Apple can't translate the pair.
    func prepare(source: Locale.Language, target: Locale.Language) async -> Bool {
        let key = (source.minimalIdentifier, target.minimalIdentifier)
        if let pair, pair == key, configuration != nil { return true }
        let status = await LanguageAvailability().status(from: source, to: target)
        if status == .unsupported { return false }
        continuation?.finish()
        let (s, c) = AsyncStream<Job>.makeStream()
        stream = s
        continuation = c
        pair = key
        configuration = TranslationSession.Configuration(source: source, target: target)
        return true
    }

    func translate(_ texts: [String]) async throws -> [String] {
        guard let continuation else { throw VDError.translation("तैयार नहीं") }
        if texts.isEmpty { return [] }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[String], Error>) in
            continuation.yield(Job(texts: texts, reply: cont))
        }
    }

    func stop() {
        continuation?.finish()
        continuation = nil
        stream = nil
        configuration = nil
        pair = nil
    }

    /// Runs inside `.translationTask`. Serves jobs until the stream ends.
    func serve(_ session: TranslationSession) async {
        guard let stream else { return }
        do {
            try await session.prepareTranslation()
        } catch {
            // the person declined the language download, or it failed: fail the jobs that come
            for await job in stream { job.reply.resume(throwing: VDError.translation(error.localizedDescription)) }
            return
        }
        for await job in stream {
            do {
                let requests = job.texts.enumerated().map {
                    TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset))
                }
                let responses = try await session.translations(from: requests)
                var out = job.texts
                for r in responses {
                    if let id = r.clientIdentifier, let i = Int(id), i < out.count { out[i] = r.targetText }
                }
                job.reply.resume(returning: out)
            } catch {
                job.reply.resume(throwing: VDError.translation(error.localizedDescription))
            }
        }
    }
}

/// Attach to the screen that is dubbing, so the translation session can live there.
struct TranslationHost: ViewModifier {
    @ObservedObject var bridge: TranslatorBridge
    func body(content: Content) -> some View {
        content.translationTask(bridge.configuration) { session in
            await bridge.serve(session)
        }
    }
}

extension View {
    func translationHost(_ bridge: TranslatorBridge) -> some View { modifier(TranslationHost(bridge: bridge)) }
}
