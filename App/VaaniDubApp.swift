import AVFoundation
import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    static var onOpenURL: ((URL) -> Void)?
    static var pendingURLs: [URL] = []

    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        if let handler = Self.onOpenURL {
            Task { @MainActor in handler(url) }
        } else {
            Self.pendingURLs.append(url)
        }
        return true
    }
}

@main
struct VaaniDubApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(state)
                // Files shared/opened from Telegram, Files, AirDrop ("Copy to VaaniDub" / "Open in VaaniDub")
                // including MKV, AVI, TS, FLV, WMV, WebM, MP4, MOV, or vaanidub:// links.
                .onOpenURL { url in
                    state.handleIncoming(url)
                }
                .onAppear {
                    AppDelegate.onOpenURL = { [weak state] url in
                        state?.handleIncoming(url)
                    }
                    if !AppDelegate.pendingURLs.isEmpty {
                        let queued = AppDelegate.pendingURLs
                        AppDelegate.pendingURLs.removeAll()
                        queued.forEach { state.handleIncoming($0) }
                    }
                    state.drainSharedInbox()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { state.drainSharedInbox() }
                }
        }
    }
}
