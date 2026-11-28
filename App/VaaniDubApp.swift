import AVFoundation
import SwiftUI

@main
struct VaaniDubApp: App {
    @StateObject private var state = AppState()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(state)
                // files shared from Telegram / Files, either via the share extension (vaanidub://…)
                // or "Open in VaaniDub"
                .onOpenURL { url in state.handleIncoming(url) }
                .onAppear { state.drainSharedInbox() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { state.drainSharedInbox() }
                }
        }
    }
}
