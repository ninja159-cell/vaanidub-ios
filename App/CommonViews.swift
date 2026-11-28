import AVFoundation
import SwiftUI
import UIKit

/// Keeps the screen from auto-locking while a video is on a playback screen. Reference-counted so
/// that pushing from one player to another (brief overlap of onAppear/onDisappear) never lets the
/// idle timer switch back on mid-playback.
@MainActor
enum KeepAwake {
    private static var count = 0
    static func acquire() {
        count += 1
        UIApplication.shared.isIdleTimerDisabled = true
    }
    static func release() {
        count = max(0, count - 1)
        if count == 0 { UIApplication.shared.isIdleTimerDisabled = false }
    }
}

extension View {
    /// While this view is on screen, the phone will not dim or lock itself.
    func keepScreenAwake() -> some View {
        self.onAppear { KeepAwake.acquire() }
            .onDisappear { KeepAwake.release() }
    }
}

enum Theme {
    static let accent = Color(red: 0.13, green: 0.78, blue: 0.66)      // peacock teal
    static let deep = Color(red: 0.03, green: 0.13, blue: 0.14)
    static let card = Color(red: 0.06, green: 0.20, blue: 0.21)
    static let gold = Color(red: 0.98, green: 0.78, blue: 0.35)
}

/// The strip under the video: the line being spoken, plus status / warnings.
struct DubStrip: View {
    @ObservedObject var engine: DubEngine
    var status: String
    var warning: String?
    var note: String? = nil
    var showSource = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let line = engine.current {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "waveform").foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(line.text).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                        if showSource && !line.source.isEmpty {
                            Text(line.source).font(.footnote).foregroundStyle(.white.opacity(0.6))
                        }
                    }
                    Spacer(minLength: 0)
                    if engine.slowed {
                        Text("धीमा").font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Theme.gold.opacity(0.9), in: Capsule()).foregroundStyle(.black)
                    }
                }
            } else if !status.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().tint(Theme.accent)
                    Text(status).font(.subheadline).foregroundStyle(.white.opacity(0.85))
                }
            } else {
                Text("डब तैयार — वीडियो चलाइए").font(.subheadline).foregroundStyle(.white.opacity(0.6))
            }
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(Theme.gold)
            }
            if let note {
                Text(note).font(.footnote).foregroundStyle(.white.opacity(0.8))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
        .background(Theme.deep)
    }
}

/// Menu to switch the dub language from anywhere.
struct LanguageMenu: View {
    @EnvironmentObject var state: AppState
    var changed: () -> Void = {}

    var body: some View {
        Menu {
            Picker("भाषा", selection: Binding(get: { state.target }, set: { state.target = $0; changed() })) {
                ForEach(DubLanguage.allCases) { l in Text("\(l.name) — \(l.hindiName)").tag(l) }
            }
        } label: {
            Label(state.target.name, systemImage: "globe")
        }
    }
}
