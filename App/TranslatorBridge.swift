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

    /// On-screen notice about the language model download. It stays until the person taps
    /// "ठीक है" (no auto-hide); a failed download offers "फिर से डाउनलोड करें".
    enum NoticePhase: Equatable { case downloading, done, failed }
    struct Notice: Equatable { var pair: String; var phase: NoticePhase }
    @Published var notice: Notice?
    /// Called after a retry from the notice succeeded, so the dub can start over.
    var onReadyAfterRetry: (@MainActor () -> Void)?
    private var retrying = false
    private var lastLanguages: (Locale.Language, Locale.Language)?

    func dismissNotice() { notice = nil }

    func retryDownload() {
        guard let langs = lastLanguages else { return }
        let (src, tgt) = langs
        retrying = true
        cancelPendingJobs()
        activeGen += 1
        prepError = nil
        serving = false
        notice?.phase = .downloading
        configuration = TranslationSession.Configuration(source: src, target: tgt)
    }

    private static func pairName(_ s: Locale.Language, _ t: Locale.Language) -> String {
        let hi = Locale(identifier: "hi")
        func name(_ l: Locale.Language) -> String {
            let code = l.languageCode?.identifier ?? l.minimalIdentifier
            return hi.localizedString(forLanguageCode: code) ?? code
        }
        return "\(name(s)) → \(name(t))"
    }

    /// Prepare a session for source -> target. Returns false when Apple can't translate the pair.
    func prepare(source: Locale.Language, target: Locale.Language) async -> Bool {
        let key = (source.minimalIdentifier, target.minimalIdentifier)
        if let pair, pair == key, configuration != nil, prepError == nil { return true }
        let status = await LanguageAvailability().status(from: source, to: target)
        if status == .unsupported { return false }
        lastLanguages = (source, target)
        if status == .supported {   // supported but not on the phone yet: it has to download
            notice = Notice(pair: Self.pairName(source, target), phase: .downloading)
        }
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
            if gen == activeGen {
                serving = true
                if notice != nil { notice?.phase = .done }
                if retrying { retrying = false; onReadyAfterRetry?() }
            }
        } catch {
            if gen == activeGen {
                retrying = false
                if notice != nil { notice?.phase = .failed }
                else if let langs = lastLanguages { notice = Notice(pair: Self.pairName(langs.0, langs.1), phase: .failed) }
            }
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
        content
            .translationTask(bridge.configuration) { session in
                await bridge.serve(session)
            }
            // A card, not an alert, so it never fights Apple's own language-download sheet.
            .overlay(alignment: .top) {
                if let n = bridge.notice {
                    ModelNoticeCard(notice: n, onOK: { bridge.dismissNotice() }, onRetry: { bridge.retryDownload() })
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: bridge.notice)
    }
}

struct ModelNoticeCard: View {
    let notice: TranslatorBridge.Notice
    let onOK: () -> Void
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).foregroundStyle(.white)
            Text(message).font(.subheadline).foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
            if notice.phase == .downloading { ProgressView().tint(.white) }
            HStack {
                Spacer()
                if notice.phase == .failed {
                    Button("फिर से डाउनलोड करें", action: onRetry).foregroundStyle(Color(red: 0.42, green: 0.62, blue: 1))
                }
                Button("ठीक है", action: onOK).fontWeight(.semibold).foregroundStyle(Color(red: 0.42, green: 0.62, blue: 1))
                    .padding(.leading, 12)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color(red: 0.08, green: 0.11, blue: 0.2).opacity(0.97)))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.15)))
        .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
    }

    private var title: String {
        switch notice.phase {
        case .downloading: return "अनुवाद मॉडल डाउनलोड हो रहा है"
        case .done: return "अनुवाद मॉडल तैयार है"
        case .failed: return "अनुवाद मॉडल डाउनलोड नहीं हुआ"
        }
    }
    private var message: String {
        switch notice.phase {
        case .downloading:
            return "\(notice.pair) अनुवाद के लिए भाषा डाउनलोड हो रही है — सिर्फ़ पहली बार। Apple की स्क्रीन आए तो \"डाउनलोड\" दबाएँ। तब तक डब रुका रहेगा; पूरा होते ही अपने-आप शुरू होगा।"
        case .done:
            return "\(notice.pair) भाषा डाउनलोड हो गई। डब शुरू हो रहा है, आगे से बिना इंटरनेट भी अनुवाद होगा।"
        case .failed:
            return "\(notice.pair) भाषा डाउनलोड नहीं हो पाई, इसलिए अभी अनुवाद वाला डब नहीं चल सकता। इंटरनेट चालू करके \"फिर से डाउनलोड करें\" दबाएँ।"
        }
    }
}

extension View {
    func translationHost(_ bridge: TranslatorBridge) -> some View { modifier(TranslationHost(bridge: bridge)) }
}
