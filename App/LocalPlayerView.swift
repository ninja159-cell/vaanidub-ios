import AVKit
import SwiftUI

struct LocalPlayerView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var session: LocalDubSession
    @State private var showSource = false
    var onSwitchToVLC: (() -> Void)? = nil

    init(url: URL, onSwitchToVLC: (() -> Void)? = nil) {
        _session = StateObject(wrappedValue: LocalDubSession(url: url))
        self.onSwitchToVLC = onSwitchToVLC
    }

    var body: some View {
        VStack(spacing: 0) {
            VideoPlayer(player: session.player)
                .aspectRatio(16 / 9, contentMode: .fit)
                .background(.black)
            if !session.finished && session.duration > 0 {
                ProgressView(value: min(1, session.processedUntil / max(session.duration, 1)))
                    .tint(Theme.accent)
                    .padding(.horizontal, 14).padding(.top, 8)
            }
            DubStrip(engine: session.engine, status: session.waiting && session.status.isEmpty ? "आगे का हिस्सा तैयार हो रहा है…" : session.status,
                     warning: session.error ?? session.warning, showSource: showSource)
            List {
                if let lang = session.sourceLanguage {
                    LabeledContent("वीडियो की भाषा", value: LangUtil.displayName(lang))
                }
                if session.usingCaptions {
                    LabeledContent("तरीका", value: "वीडियो की सबटाइटल से (तेज़)")
                }
                // Dub language, changeable right here.
                Picker("डब की भाषा", selection: Binding(
                    get: { state.target },
                    set: { newLang in
                        guard newLang != state.target else { return }
                        state.target = newLang
                        session.restart(state: state)
                    })) {
                    ForEach(DubLanguage.allCases, id: \.self) { l in Text(l.hindiName).tag(l) }
                }
                Toggle("मूल लाइन भी दिखाएँ", isOn: $showSource)
                Section("लाइनें") {
                    LinesList(engine: session.engine)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
        .background(Theme.deep.ignoresSafeArea())
        .translationHost(session.translator)
        .navigationTitle(session.url.deletingPathExtension().lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onSwitchToVLC {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        session.close()
                        onSwitchToVLC()
                    } label: {
                        Label("VLC मोड", systemImage: "film")
                    }
                }
            }
        }
        .keepScreenAwake()
        .onAppear {
            session.start(state: state)
            // Auto-route to VLC if AVPlayer cannot decode this mp4/mov container's video/audio stream
            if let onSwitchToVLC {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if session.player.currentItem?.status == .failed {
                        session.close()
                        onSwitchToVLC()
                    }
                }
            }
        }
        .onDisappear { session.close() }
    }
}

struct LinesList: View {
    @ObservedObject var engine: DubEngine
    var body: some View {
        ForEach(engine.lines) { l in
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalDubSession.clock(l.start)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                Text(l.text).font(.callout).fontWeight(engine.current?.id == l.id ? .bold : .regular)
            }
        }
    }
}
