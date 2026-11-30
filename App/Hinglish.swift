import Foundation
import JavaScriptCore

/// Runs the desktop VaaniDub's hinglish.js (the same rules, unchanged) in JavaScriptCore
/// on a dedicated background serial queue so converting hundreds of cues never blocks the main thread.
final class Hinglish: @unchecked Sendable {
    static let shared = Hinglish()

    private let queue = DispatchQueue(label: "com.vaanidub.hinglish", qos: .userInitiated)
    private var context: JSContext?
    private var function: JSValue?
    private var loaded = false

    private init() {}

    private func ensureLoadedOnQueue() {
        guard !loaded else { return }
        loaded = true
        guard let url = Bundle.main.url(forResource: "hinglish", withExtension: "js", subdirectory: "Resources/js")
                ?? Bundle.main.url(forResource: "hinglish", withExtension: "js", subdirectory: "js")
                ?? Bundle.main.url(forResource: "hinglish", withExtension: "js"),
              let src = try? String(contentsOf: url, encoding: .utf8),
              let ctx = JSContext() else {
            context = nil
            function = nil
            return
        }
        ctx.exceptionHandler = { _, e in print("hinglish.js:", e?.toString() ?? "?") }
        ctx.evaluateScript("var module = { exports: {} }; var exports = module.exports;")
        ctx.evaluateScript(src)
        context = ctx
        function = ctx.objectForKeyedSubscript("module")?.objectForKeyedSubscript("exports")?.objectForKeyedSubscript("toHinglish")
    }

    private func convertOnQueue(_ hindi: String, english: String?) -> String {
        ensureLoadedOnQueue()
        guard let function, !function.isUndefined, !hindi.isEmpty else { return hindi }
        let out = function.call(withArguments: [hindi, english ?? ""])
        guard let s = out?.toString(), !s.isEmpty, s != "undefined" else { return hindi }
        return s
    }

    /// Synchronous single-line conversion (safe from any thread; prefer `convertAsync` / `convertBatch` on MainActor).
    func convert(_ hindi: String, english: String?) -> String {
        queue.sync { convertOnQueue(hindi, english: english) }
    }

    /// Async single-line conversion off the main thread.
    func convertAsync(_ hindi: String, english: String?) async -> String {
        await withCheckedContinuation { cont in
            queue.async {
                cont.resume(returning: self.convertOnQueue(hindi, english: english))
            }
        }
    }

    /// Async batch conversion off the main thread (eliminates main-thread freezes when loading YouTube/subtitle tracks).
    func convertBatch(_ items: [(hindi: String, english: String?)]) async -> [String] {
        guard !items.isEmpty else { return [] }
        return await withCheckedContinuation { cont in
            queue.async {
                let results = items.map { self.convertOnQueue($0.hindi, english: $0.english) }
                cont.resume(returning: results)
            }
        }
    }
}
