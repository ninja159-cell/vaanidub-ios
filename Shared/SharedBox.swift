import Foundation

/// The App Group container both the main app and the share extension can see. The extension drops
/// a shared video here; the app picks it up when it next becomes active.
enum SharedBox {
    static let appGroup = "group.com.vaanidub.app"

    static var inbox: URL? {
        guard let c = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else { return nil }
        let d = c.appendingPathComponent("Inbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Save a copy of an incoming file into the inbox. Returns the saved URL.
    @discardableResult
    static func save(_ url: URL) -> URL? {
        guard let dir = inbox else { return nil }
        let dest = dir.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.copyItem(at: url, to: dest); return dest } catch { return nil }
    }

    /// List everything waiting in the inbox (the app removes each after importing).
    static func drain() -> [URL] {
        guard let dir = inbox else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
    }
}
