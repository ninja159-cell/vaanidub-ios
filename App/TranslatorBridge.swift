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
        let id: UUID
        let texts: [String]
        let reply: CheckedContinuation<[String], Error>
    }

    @Published var configuration: TranslationSession.Configuration?
    private var pendingJobs: [Job] = []
    private var waiter: CheckedContinuation<Job?, Never>?
    private var activeGen = 0
    private var pair: (String, String)?
    private var prepError: Error?
    /// Jobs the session is translating right now, and the ones whose caller already gave up.
    private var inFlight: Set<UUID> = []
    private var timedOut: Set<UUID> = []
    /// True once the current session finished preparing (models present) and serves jobs.
    private var serving = false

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
        serving = false
        configuration = TranslationSession.Configuration(source: source, target: target)
        return true
    }

    /// True only when the on-device models for this pair are already downloaded (never prompts).
    func isInstalled(source: Locale.Language, target: Locale.Language) async -> Bool {
        let status = await LanguageAvailability().status(from: source, to: target)
        return status == .installed
    }

    /// Translate a batch. Never hangs: if Apple's session does not answer in time (download sheet
    /// not shown, view not on screen, model still downloading) it throws, so the dub can fall back.
    func translate(_ texts: [String], timeout: Double? = nil) async throws -> [String] {
        guard configuration != nil else { throw VDError.translation("तैयार नहीं") }
        if let prepError { throw prepError }
        if texts.isEmpty { return [] }
        let id = UUID()
        let limit = timeout ?? max(25, 8 + Double(texts.count) * 0.12)
        let timer = Task { @MainActor [weak self] in
            var waited: Double = 0
            // While Apple is still downloading the language (session not serving yet) allow up to
            // 2 minutes; once it serves, a batch must come back within `limit`.
            while waited < 120 {
                try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                waited += limit
                if self.serving || waited >= 120 { break }
            }
            guard !Task.isCancelled else { return }
            self?.failJob(id, VDError.translation("अनुवाद में बहुत समय लग रहा है"))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[String], Error>) in
                let job = Job(id: id, texts: texts, reply: cont)
                if let w = waiter {
                    waiter = nil
                    w.resume(returning: job)
                } else {
                    pendingJobs.append(job)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.failJob(id, CancellationError()) }
        }
    }

    /// Fails a job that is still queued (not yet picked up by the session). Jobs already being
    /// translated are answered by `serve` and are not touched here.
    private func failJob(_ id: UUID, _ error: Error) {
        if let i = pendingJobs.firstIndex(where: { $0.id == id }) {
            let job = pendingJobs.remove(at: i)
            job.reply.resume(throwing: error)
        } else if inFlight.contains(id) {
            timedOut.insert(id)
        }
    }

    func stop() {
        serving = false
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
        serving = false
        do {
            try await session.prepareTranslation()
            if gen == activeGen { serving = true }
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
            inFlight.insert(job.id)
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
            inFlight.remove(job.id)
            timedOut.remove(job.id)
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
