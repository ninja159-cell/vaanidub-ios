import Foundation
import JavaScriptCore

/// Runs the desktop VaaniDub's hinglish.js (the same rules, unchanged) in JavaScriptCore:
/// formal "shuddh" Hindi -> the everyday Hindi people speak, with common English words.
@MainActor
final class Hinglish {
    static let shared = Hinglish()
    private let context: JSContext?
    private let function: JSValue?

    private init() {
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

    /// `english` is the original English line when there is one (enables the English-word tier).
    func convert(_ hindi: String, english: String?) -> String {
        guard let function, !function.isUndefined else { return hindi }
        let out = function.call(withArguments: [hindi, english ?? ""])
        guard let s = out?.toString(), !s.isEmpty, s != "undefined" else { return hindi }
        return s
    }
}
