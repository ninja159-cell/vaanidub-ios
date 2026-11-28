import SwiftUI
import WebKit

/// Any other website: browse it, and when a page has a real video file, download and dub it.
@MainActor
final class WebFinder: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate {
    @Published var videos: [URL] = []
    @Published var onlyStreams = false
    @Published var title = ""
    @Published var youtubeID: String?
    weak var webView: WKWebView?
    let start: URL

    init(start: URL) { self.start = start }

    func makeWebView() -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: ScriptLoader.js("web-find"), injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        ucc.add(WeakScriptHandler(self), name: "vdweb")
        cfg.userContentController = ucc
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.load(URLRequest(url: start))
        webView = wv
        return wv
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any], (m["type"] as? String) == "videos" else { return }
        let urls = (m["urls"] as? [String] ?? []).compactMap(URL.init(string:))
        videos = urls
        onlyStreams = urls.isEmpty && ((m["blob"] as? Bool) ?? false)
        if let t = m["title"] as? String { title = t }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if let url = navigationAction.request.url, let id = LinkRouter.youtubeID(url), navigationAction.targetFrame?.isMainFrame ?? true {
            youtubeID = id
            return .cancel
        }
        return .allow
    }
}

struct WebBrowserView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var finder: WebFinder

    init(url: URL) { _finder = StateObject(wrappedValue: WebFinder(start: url)) }

    var body: some View {
        VStack(spacing: 0) {
            WebViewHost { finder.makeWebView() }
            VStack(alignment: .leading, spacing: 8) {
                if let first = finder.videos.first {
                    Button {
                        state.path.append(.download(first))
                    } label: {
                        Label("यह वीडियो \(state.target.hindiName) में डब करें", systemImage: "waveform.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                    if finder.videos.count > 1 {
                        Text("इस पेज पर \(finder.videos.count) वीडियो मिले — पहला लिया जाएगा।").font(.caption).foregroundStyle(.secondary)
                    }
                } else if finder.onlyStreams {
                    Text("यह साइट वीडियो की सीधी फाइल नहीं देती। वीडियो डाउनलोड करें (या Telegram में भेजें), फिर Share → VaaniDub या “फाइल से चलाएँ”।")
                        .font(.footnote).foregroundStyle(.white.opacity(0.85))
                } else {
                    Text("वीडियो चलाइए — सीधी फाइल मिलते ही यहाँ “डब करें” बटन आएगा।")
                        .font(.footnote).foregroundStyle(.white.opacity(0.7))
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.deep)
        }
        .navigationTitle(finder.title.isEmpty ? (finder.start.host ?? "वेब") : finder.title)
        .navigationBarTitleDisplayMode(.inline)
        .keepScreenAwake()
        .onChange(of: finder.youtubeID) { _, id in
            if let id { state.path.append(.youtube(id)); finder.youtubeID = nil }
        }
    }
}

/// Downloads a direct video link into the app's folder, then opens it for dubbing.
@MainActor
final class Downloader: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published var progress: Double = 0
    @Published var bytes: Int64 = 0
    @Published var error: String?
    @Published var done: URL?
    private var session: URLSession?
    let url: URL

    init(url: URL) { self.url = url }

    func start() {
        guard session == nil else { return }
        let s = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        session = s
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        s.downloadTask(with: req).resume()
    }

    func cancel() { session?.invalidateAndCancel() }

    nonisolated func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite t: Int64) {
        MainActor.assumeIsolated {
            bytes = w
            progress = t > 0 ? Double(w) / Double(t) : 0
        }
    }

    nonisolated func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // the temp file disappears after this call returns: move it now
        let name = Downloader.fileName(for: downloadTask.response?.suggestedFilename, url: downloadTask.originalRequest?.url)
        var dest = VideoLibrary.folder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dest.path) {
            dest = VideoLibrary.folder.appendingPathComponent("\(Int(Date().timeIntervalSince1970))-\(name)")
        }
        let result: Result<URL, Error>
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            result = .success(dest)
        } catch {
            result = .failure(error)
        }
        MainActor.assumeIsolated {
            switch result {
            case .success(let u): done = u
            case .failure(let e): error = e.localizedDescription
            }
        }
    }

    nonisolated func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        guard let e else { return }
        MainActor.assumeIsolated {
            if (e as NSError).code != NSURLErrorCancelled { error = e.localizedDescription }
        }
    }

    nonisolated static func fileName(for suggested: String?, url: URL?) -> String {
        var n = suggested ?? url?.lastPathComponent ?? "video.mp4"
        if n.isEmpty || n == "/" { n = "video.mp4" }
        if !n.contains(".") { n += ".mp4" }
        return n.replacingOccurrences(of: "/", with: "_")
    }
}

struct DownloadView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var dl: Downloader

    init(url: URL) { _dl = StateObject(wrappedValue: Downloader(url: url)) }

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "arrow.down.circle").font(.system(size: 54)).foregroundStyle(Theme.accent)
            Text("वीडियो डाउनलोड हो रहा है…").font(.headline)
            Text(dl.url.host ?? "").font(.caption).foregroundStyle(.secondary)
            if dl.progress > 0 {
                ProgressView(value: dl.progress).tint(Theme.accent).padding(.horizontal, 40)
            } else {
                ProgressView().tint(Theme.accent)
            }
            Text(ByteCountFormatter.string(fromByteCount: dl.bytes, countStyle: .file)).font(.caption.monospacedDigit())
            if let e = dl.error {
                Text("डाउनलोड नहीं हुआ: \(e)").font(.footnote).foregroundStyle(Theme.gold).multilineTextAlignment(.center).padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.deep.ignoresSafeArea())
        .foregroundStyle(.white)
        .navigationTitle("डाउनलोड")
        .onAppear { dl.start() }
        .onDisappear { if dl.done == nil { dl.cancel() } }
        .onChange(of: dl.done) { _, u in
            if let u {
                if !state.path.isEmpty { state.path.removeLast() }
                state.path.append(.local(u))
            }
        }
    }
}
