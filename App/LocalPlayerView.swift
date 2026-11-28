import AVFoundation
import AVKit
import SwiftUI
import UIKit

struct LocalPlayerView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var session: LocalDubSession
    @State private var showSource = false
    @State private var isFullScreen = false
    @State private var fsShowControls = true
    @State private var fsCaptions = true
    @State private var orbPanelOpen = false
    @State private var hideTask: Task<Void, Never>?
    var onSwitchToVLC: (() -> Void)? = nil

    init(url: URL, onSwitchToVLC: (() -> Void)? = nil) {
        _session = StateObject(wrappedValue: LocalDubSession(url: url))
        self.onSwitchToVLC = onSwitchToVLC
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                VideoPlayer(player: session.player)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .background(.black)

                Button {
                    isFullScreen = true
                    scheduleHideFSControls()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(.black.opacity(0.65), in: Circle())
                }
                .padding(10)
                .accessibilityLabel("Fullscreen")
            }

            if !session.finished && session.duration > 0 {
                ProgressView(value: min(1, session.processedUntil / max(session.duration, 1)))
                    .tint(Theme.accent)
                    .padding(.horizontal, 14).padding(.top, 8)
            }
            DubStrip(
                engine: session.engine,
                status: !session.dubEnabled
                    ? "डब बंद है — मूल आवाज़ चल रही है"
                    : (session.waiting && session.status.isEmpty ? "आगे का हिस्सा तैयार हो रहा है…" : session.status),
                warning: session.error ?? session.warning,
                showSource: showSource
            )
            List {
                if let lang = session.sourceLanguage {
                    LabeledContent("वीडियो की भाषा", value: LangUtil.displayName(lang))
                }
                if session.usingCaptions {
                    LabeledContent("तरीका", value: "वीडियो की सबटाइटल से (तेज़)")
                }
                Toggle("डब आवाज़ चालू", isOn: Binding(
                    get: { session.dubEnabled },
                    set: { session.setDubEnabled($0, state: state) }
                ))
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
                Picker("स्पीड (Speed)", selection: Binding(
                    get: { session.userSpeed },
                    set: { session.setUserSpeed($0) }
                )) {
                    Text("0.75×").tag(Float(0.75))
                    Text("1×").tag(Float(1.0))
                    Text("1.25×").tag(Float(1.25))
                    Text("1.5×").tag(Float(1.5))
                    Text("2×").tag(Float(2.0))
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
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    isFullScreen = true
                    scheduleHideFSControls()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                if let onSwitchToVLC {
                    Button {
                        session.close()
                        onSwitchToVLC()
                    } label: {
                        Label("VLC मोड", systemImage: "film")
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $isFullScreen) {
            fullScreenPlayer
                .keepScreenAwake()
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
        .onDisappear {
            guard !isFullScreen else { return }
            hideTask?.cancel()
            session.close()
        }
    }

    private var fullScreenPlayer: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            AVPlayerLayerSurface(player: session.player)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        fsShowControls.toggle()
                    }
                    if fsShowControls { scheduleHideFSControls() }
                }

            if fsShowControls {
                ZStack {
                    Color.black.opacity(0.36)
                        .ignoresSafeArea()
                        .onTapGesture {
                            if orbPanelOpen {
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) { orbPanelOpen = false }
                            } else {
                                withAnimation(.easeInOut(duration: 0.18)) { fsShowControls = false }
                            }
                        }

                    HStack(spacing: 38) {
                        Button {
                            session.skip(by: -10)
                            scheduleHideFSControls()
                        } label: {
                            Image(systemName: "gobackward.10")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(.white)
                        }

                        Button {
                            session.userTogglePlay()
                            scheduleHideFSControls()
                        } label: {
                            Image(systemName: session.playingNow ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 52))
                                .foregroundStyle(.white)
                        }

                        Button {
                            session.skip(by: 10)
                            scheduleHideFSControls()
                        } label: {
                            Image(systemName: "goforward.10")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }

                    VStack {
                        HStack {
                            Button {
                                orbPanelOpen = false
                                isFullScreen = false
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(.white.opacity(0.9))
                                    .padding(16)
                            }
                            Text(session.url.deletingPathExtension().lastPathComponent)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Spacer()
                        }
                        Spacer()
                        HStack(spacing: 10) {
                            Text(LocalDubSession.clock(session.currentTime))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.white)

                            Slider(
                                value: Binding(
                                    get: { session.duration > 0 ? min(1, max(0, session.currentTime / session.duration)) : 0 },
                                    set: { session.seek(to: $0); scheduleHideFSControls() }
                                ),
                                in: 0...1
                            )
                            .tint(Theme.accent)

                            Text(LocalDubSession.clock(session.duration))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.white)

                            Button {
                                orbPanelOpen = false
                                isFullScreen = false
                            } label: {
                                Image(systemName: "arrow.down.right.and.arrow.up.left")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(4)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 22)
                    }
                }
            }

            if fsCaptions, session.dubEnabled, let line = session.engine.current {
                VStack {
                    Spacer()
                    Text(line.text)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.74), in: RoundedRectangle(cornerRadius: 10))
                        .padding(.bottom, fsShowControls ? 76 : 24)
                }
                .allowsHitTesting(false)
            }

            FullscreenAssistantOrb(
                controlsVisible: fsShowControls,
                panelOpen: $orbPanelOpen,
                dubEnabled: session.dubEnabled,
                onToggleDub: { session.setDubEnabled($0, state: state) },
                dubLanguage: state.target,
                onSelectLanguage: { newLang in
                    state.target = newLang
                    session.restart(state: state)
                },
                captionsEnabled: fsCaptions,
                onToggleCaptions: { fsCaptions = $0 },
                playbackSpeed: session.userSpeed,
                onSelectSpeed: { session.setUserSpeed($0) },
                statusText: !session.status.isEmpty ? session.status : (session.dubEnabled ? "डब चालू · \(state.target.hindiName)" : "डब बंद"),
                onInteract: { scheduleHideFSControls() }
            )
        }
    }

    private func scheduleHideFSControls() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, session.playingNow, !orbPanelOpen else { return }
            withAnimation(.easeInOut(duration: 0.2)) { fsShowControls = false }
        }
    }
}

private struct AVPlayerLayerSurface: UIViewRepresentable {
    let player: AVPlayer

    final class PlayerUIView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> PlayerUIView {
        let v = PlayerUIView()
        v.backgroundColor = .black
        v.playerLayer.videoGravity = .resizeAspect
        v.playerLayer.player = player
        return v
    }

    func updateUIView(_ uiView: PlayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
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
