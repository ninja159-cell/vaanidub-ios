import UIKit
import UniformTypeIdentifiers

/// Receives a video (or any file / link) shared from another app — Telegram, Files, Safari — copies
/// it into the shared App Group inbox, then opens VaaniDub to play it. No visible UI: it does its
/// work and returns straight away.
class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        process()
    }

    private let fileTypes = [
        UTType.movie.identifier, UTType.video.identifier, UTType.audiovisualContent.identifier,
        UTType.mpeg4Movie.identifier, UTType.quickTimeMovie.identifier, UTType.audio.identifier,
        UTType.data.identifier, UTType.item.identifier,
    ]

    private func process() {
        guard let item = extensionContext?.inputItems.first as? NSExtensionItem,
              let providers = item.attachments, !providers.isEmpty else { return finish() }

        for p in providers {
            // a plain link (e.g. a YouTube URL shared as text/URL)
            if p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                p.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { obj, _ in
                    if let url = obj as? URL, !url.isFileURL { self.openApp(link: url.absoluteString) }
                    else if let url = obj as? URL { SharedBox.save(url); self.openApp(link: nil) }
                    self.finish()
                }
                return
            }
            if let type = fileTypes.first(where: { p.hasItemConformingToTypeIdentifier($0) }) {
                p.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                    if let url = url { SharedBox.save(url) }
                    self.openApp(link: nil)
                    self.finish()
                }
                return
            }
        }
        finish()
    }

    /// Opens the host app via its URL scheme, walking the responder chain to reach UIApplication
    /// (an extension has no UIApplication.shared).
    private func openApp(link: String?) {
        var comps = URLComponents()
        comps.scheme = "vaanidub"
        comps.host = "shared"
        if let link { comps.queryItems = [URLQueryItem(name: "url", value: link)] }
        guard let url = comps.url else { return }
        let selector = sel_registerName("openURL:")
        var responder: UIResponder? = self
        while let r = responder {
            if r.responds(to: selector) { r.perform(selector, with: url); return }
            responder = r.next
        }
    }

    private func finish() {
        DispatchQueue.main.async {
            self.extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
        }
    }
}
