import AVFoundation
import SwiftUI

@main
struct VaaniDubApp: App {
    @StateObject private var state = AppState()

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(state)
                // files shared from Telegram / Files ("Open in VaaniDub")
                .onOpenURL { url in state.open(url: url) }
        }
    }
}
