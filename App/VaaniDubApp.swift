import AVFoundation
import os
import SwiftUI
import UIKit

/// Lightweight background watchdog that logs if the main thread is blocked for > 500 ms.
final class MainThreadHangDetector: @unchecked Sendable {
    static let shared = MainThreadHangDetector()
    private static let logger = Logger(subsystem: "com.vaanidub.app", category: "HangDetector")

    private let lock = NSLock()
    private var started = false
    private var thread: Thread?

    func start() {
        lock.lock()
        guard !started else { lock.unlock(); return }
        started = true
        lock.unlock()

        let t = Thread {
            let pollInterval: TimeInterval = 0.25
            let thresholdMs: Double = 500.0
            while !Thread.current.isCancelled {
                let sem = DispatchSemaphore(value: 0)
                let t0 = CFAbsoluteTimeGetCurrent()
                DispatchQueue.main.async {
                    sem.signal()
                }
                let waitRes = sem.wait(timeout: .now() + 0.50)
                if waitRes == .timedOut {
                    // Main thread was blocked > 500 ms; measure total stall duration up to 10 s
                    _ = sem.wait(timeout: .now() + 9.5)
                    let blockedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                    if blockedMs >= thresholdMs {
                        Self.logger.warning("[VaaniDub][HANG] Main thread blocked for \(Int(blockedMs)) ms")
                    }
                }
                Thread.sleep(forTimeInterval: pollInterval)
            }
        }
        t.name = "com.vaanidub.hang-detector"
        t.qualityOfService = .utility
        thread = t
        t.start()
    }
}

/// Manages programmatic orientation requests (landscape in fullscreen, flexible otherwise) on iOS 18.
@MainActor
enum OrientationHelper {
    static var lockedMask: UIInterfaceOrientationMask = .allButUpsideDown

    static func setFullScreen(_ fullScreen: Bool) {
        let mask: UIInterfaceOrientationMask = fullScreen ? .landscape : .allButUpsideDown
        lockedMask = mask
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        scene.windows.forEach { $0.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
        let prefs = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: fullScreen ? .landscapeRight : .portrait)
        scene.requestGeometryUpdate(prefs) { _ in }
        if !fullScreen {
            // After returning to portrait, restore all orientations cleanly so manual rotation still works
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 350_000_000)
                if lockedMask == .allButUpsideDown {
                    let allPrefs = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: .allButUpsideDown)
                    scene.requestGeometryUpdate(allPrefs) { _ in }
                }
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    static var onOpenURL: ((URL) -> Void)?
    static var pendingURLs: [URL] = []

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { OrientationHelper.lockedMask }
    }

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
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        MainThreadHangDetector.shared.start()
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
