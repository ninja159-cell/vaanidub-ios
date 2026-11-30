import Foundation
import SwiftUI
import Translation

/// Apple's on-device Translation framework only hands out a TranslationSession inside
/// `.translationTask { session in … }` on a visible view. This bridge keeps that closure alive
/// and feeds it batches of text from anywhere in the app, cancelling queued continuations cleanly
/// on stop or language switch so callers never hang or leak.
@MainActor
final class TranslatorBridge: ObservableObject {
    struct Job: Sendable {
        let texts: [String]
        let reply: CheckedContinuation<[String], Error>
    }

    @Published var configuration: TranslationSession.Configuration?
    private var pendingJobs: [Job] = []
    private var waiter: CheckedContinuation<Job?, Never>?
    private var activeGen = 0
    private var pair: (String, String)?
    private var prepError: Error?

    /// Prepare a session for source -> target. Returns false when Apple can't translate the pair.
    func prepare(source: Locale.Language, target: Locale.Language) async -> Bool {
        let key = (source.minimalIdentifier, target.minimalIdentifier)
        if let pair, pair == key, configuration != nil, prepError == nil { return true }
        let status = await LanguageAvailability().status(from: source, to: target)
        if status == .unsupported { return false }
        cancelPendingJobs()
        activeGen += 1
        pair = key
        prepError = nil
        configuration = TranslationSession.Configuration(source: source, target: target)
        return true
    }

    /// True only when the on-device models for this pair are already downloaded (never prompts).
    func isInstalled(source: Locale.Language, target: Locale.Language) async -> Bool {
        let status = await LanguageAvailability().status(from: source, to: target)
        return status == .installed
    }

    func translate(_ texts: [String]) async throws -> [String] {
        guard configuration != nil else { throw VDError.translation("तैयार नहीं") }
        if let prepError { throw prepError }
        if texts.isEmpty { return [] }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[String], Error>) in
            let job = Job(texts: texts, reply: cont)
            if let w = waiter {
                waiter = nil
                w.resume(returning: job)
            } else {
                pendingJobs.append(job)
            }
        }
    }

    func stop() {
        activeGen += 1
        cancelPendingJobs()
        configuration = nil
        pair = nil
        prepError = nil
    }

    private func cancelPendingJobs() {
        if let w = waiter {
            waiter = nil
            w.resume(returning: nil)
        }
        let queued = pendingJobs
        pendingJobs.removeAll()
        for job in queued {
            job.reply.resume(throwing: CancellationError())
        }
    }

    private func cancelWaiter(ifGen gen: Int) {
        if gen == activeGen, let w = waiter {
            waiter = nil
            w.resume(returning: nil)
        }
    }

    private func awaitNextJob(forGen gen: Int) async -> Job? {
        await withCheckedContinuation { (cont: CheckedContinuation<Job?, Never>) in
            guard gen == self.activeGen, !Task.isCancelled else {
                cont.resume(returning: nil)
                return
            }
            if let old = self.waiter {
                old.resume(returning: nil)
            }
            self.waiter = cont
        }
    }

    private func nextJob(forGen gen: Int) async -> Job? {
        guard gen == activeGen, !Task.isCancelled else { return nil }
        if !pendingJobs.isEmpty {
            return pendingJobs.removeFirst()
        }
        return await withTaskCancellationHandler {
            await self.awaitNextJob(forGen: gen)
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiter(ifGen: gen)
            }
        }
    }

    /// Runs inside `.translationTask`. Serves jobs until configuration changes or `stop()` is called.
    func serve(_ session: TranslationSession) async {
        let gen = activeGen
        do {
            try await session.prepareTranslation()
        } catch {
            // The person declined the language download, or it failed: fail current and future jobs immediately.
            let wrapped = VDError.translation(error.localizedDescription)
            if gen == activeGen {
                prepError = wrapped
                let queued = pendingJobs
                pendingJobs.removeAll()
                for job in queued {
                    job.reply.resume(throwing: wrapped)
                }
            }
            return
        }
        while let job = await nextJob(forGen: gen) {
            if Task.isCancelled || gen != activeGen {
                job.reply.resume(throwing: CancellationError())
                break
            }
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
