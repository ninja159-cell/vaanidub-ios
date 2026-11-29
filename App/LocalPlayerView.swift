import AVFoundation
import AVKit
import SwiftUI
import UIKit

struct LocalPlayerView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var session: LocalDubSession
    @State private var showSource = false
    @State private var showControls = true
    @State private var isFullScreen = false
    @State private var isLocked = false
    @State private var isZoomFill = false
    @State private var fsCaptions = true
    @State private var orbPanelOpen = false
    @State private var hideTask: Task<Void, Never>?
    var onSwitchToVLC: (() -> Void)? = nil

    private static let speeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    init(url: URL, onSwitchToVLC: (() -> Void)? = nil) {
        _session = StateObject(wrappedValue: LocalDubSession(url: url))
        self.onSwitchToVLC = onSwitchToVLC
    }

    var body: some View {
        VStack(spacing: 0) {
            playerViewport(fullScreen: false)
                .aspectRatio(16 / 9, contentMode: .fit)
                .background(.black)

            if !session.finished && session.duration > 0 && session.processedUntil > 0 {
                ProgressView(value: min(1, session.processedUntil / max(session.duration, 1)))
                    .tint(Theme.accent)
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
            }

            DubStrip(
                engine: session.engine,
                status: session.displayStatus,
                warning: session.error ?? session.warning,
                showSource: showSource
            )

            List {
                if let lang = session.sourceLanguage {
                    LabeledContent("वीडियो की भाषा", value: LangUtil.displayName(lang))
                        .listRowBackground(Theme.card)
                }
                if session.usingCaptions {
                    LabeledContent("तरीका", value: "वीडियो की सबटाइटल से (तेज़)")
                        .listRowBackground(Theme.card)
                }
                Toggle("डब आवाज़ चालू", isOn: Binding(
                    get: { session.dubEnabled },
                    set: { session.setDubEnabled($0, state: state) }
                ))
                .listRowBackground(Theme.card)

                Picker("डब की भाषा", selection: Binding(
                    get: { state.target },
                    set: { newLang in
                        guard newLang != state.target else { return }
                        state.target = newLang
                        session.restart(state: state)
                    })) {
                    ForEach(DubLanguage.allCases, id: \.self) { l in Text(l.hindiName).tag(l) }
                }
                .listRowBackground(Theme.card)

                Picker("स्पीड (Speed)", selection: Binding(
                    get: { session.userSpeed },
                    set: { session.setUserSpeed($0) }
                )) {
                    ForEach(Self.speeds, id: \.self) { s in
                        Text(s == floor(s) ? "\(Int(s))×" : String(format: "%.2g×", s)).tag(s)
                    }
                }
                .listRowBackground(Theme.card)

                if session.currentTime > 10 {
                    Button {
                        WatchProgressStore.shared.remove(for: session.url)
                        session.seek(to: 0)
                    } label: {
                        Label("शुरू से चलाएँ (0:00)", systemImage: "arrow.counterclockwise")
                            .foregroundStyle(Theme.accent)
                    }
                    .listRowBackground(Theme.card)
                }

                Toggle("मूल लाइन भी दिखाएँ", isOn: $showSource)
                    .listRowBackground(Theme.card)

                Section("लाइनें") {
                    LinesList(engine: session.engine) { lineStart in
                        if session.duration > 0 {
                            session.seek(to: lineStart / session.duration)
                        }
                    }
                    .listRowBackground(Theme.card)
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
                if session.pip.isSupported && (session.pipPossible || session.pipActive) {
                    Button {
                        session.pip.toggle()
                    } label: {
                        Image(systemName: session.pipActive ? "pip.exit" : "pip.enter")
                            .frame(minWidth: 36, minHeight: 44)
                    }
                    .accessibilityLabel("Picture in Picture")
                }
                Button {
                    isFullScreen = true
                    showControls = true
                    scheduleHideControls()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .frame(minWidth: 36, minHeight: 44)
                }
                .accessibilityLabel("Fullscreen")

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
            scheduleHideControls()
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

    @ViewBuilder
    private func playerViewport(fullScreen: Bool) -> some View {
        ZStack {
            AVPlayerLayerSurface(
                session: session,
                isFullScreenSurface: fullScreen,
                isZoomFill: isZoomFill
            )

            PlayerInteractiveOverlay(
                title: session.url.deletingPathExtension().lastPathComponent,
                fullScreen: fullScreen,
                isPlaying: session.playingNow,
                isBufferingOrGating: session.dubEnabled && session.waiting,
                currentTime: session.currentTime,
                duration: session.duration,
                userSpeed: session.userSpeed,
                showControls: $showControls,
                isLocked: $isLocked,
                isZoomFill: $isZoomFill,
                engine: session.engine,
                dubEnabled: session.dubEnabled,
                waitingForDub: session.waiting && session.dubEnabled,
                targetLanguage: state.target,
                showDubLag: state.showDubLag,
                showPiPButton: session.pip.isSupported && (session.pipPossible || session.pipActive),
                isPiPActive: session.pipActive,
                onTogglePiP: { session.pip.toggle() },
                onTogglePlay: { session.userTogglePlay() },
                onSkip: { session.skip(by: $0) },
                onScrubChanged: { frac, editing in session.handleScrub(fraction: frac, editing: editing) },
                onSelectSpeed: { session.setUserSpeed($0) },
                onToggleFullScreen: {
                    orbPanelOpen = false
                    isFullScreen.toggle()
                    showControls = true
                    scheduleHideControls()
                },
                onCloseFullScreen: {
                    orbPanelOpen = false
                    isFullScreen = false
                },
                onActivity: { scheduleHideControls() }
            )
        }
    }

    private var fullScreenPlayer: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            playerViewport(fullScreen: true)
                .ignoresSafeArea()

            if fsCaptions, session.dubEnabled, let line = session.engine.current {
                VStack {
                    Spacer()
                    Text(line.text)
                        .font(.system(size: 18, weight: .semibold))
                        .lineSpacing(4)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.74), in: RoundedRectangle(cornerRadius: 10))
                        .padding(.bottom, (showControls && !isLocked) ? 78 : 26)
                }
                .allowsHitTesting(false)
            }

            if !isLocked {
                FullscreenAssistantOrb(
                    controlsVisible: showControls,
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
                    statusText: !session.displayStatus.isEmpty
                        ? session.displayStatus
                        : (session.dubEnabled ? "डब चालू · \(state.target.hindiName)" : "डब बंद"),
                    onInteract: { scheduleHideControls() }
                )
            }
        }
    }

    private func scheduleHideControls() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, !session.isScrubbing, !orbPanelOpen else { return }
            if session.playingNow || isLocked {
                withAnimation(.easeOut(duration: 0.2)) { showControls = false }
            }
        }
    }
}

private struct AVPlayerLayerSurface: UIViewRepresentable {
    @ObservedObject var session: LocalDubSession
    let isFullScreenSurface: Bool
    let isZoomFill: Bool

    final class PlayerUIView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var isFullScreen = false
        weak var ownerSession: LocalDubSession?
    }

    func makeUIView(context: Context) -> PlayerUIView {
        let v = PlayerUIView()
        v.backgroundColor = .black
        v.clipsToBounds = true
        v.isUserInteractionEnabled = false
        v.isFullScreen = isFullScreenSurface
        v.ownerSession = session
        v.playerLayer.videoGravity = isZoomFill ? .resizeAspectFill : .resizeAspect
        if isFullScreenSurface {
            session.attachFullScreenLayer(v.playerLayer)
        } else {
            session.attachInlineLayer(v.playerLayer)
        }
        return v
    }

    func updateUIView(_ uiView: PlayerUIView, context: Context) {
        let targetGravity: AVLayerVideoGravity = isZoomFill ? .resizeAspectFill : .resizeAspect
        if uiView.playerLayer.videoGravity != targetGravity {
            uiView.playerLayer.videoGravity = targetGravity
        }
    }

    static func dismantleUIView(_ uiView: PlayerUIView, coordinator: ()) {
        guard uiView.isFullScreen else { return }
        let layer = uiView.playerLayer
        let session = uiView.ownerSession
        Task { @MainActor in
            session?.detachFullScreenLayer(layer)
        }
    }
}

struct LinesList: View {
    @ObservedObject var engine: DubEngine
    var onTapLine: ((Double) -> Void)? = nil

    var body: some View {
        ForEach(engine.lines) { l in
            let active = engine.current?.id == l.id
            Button {
                onTapLine?(l.start)
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Text(LocalDubSession.clock(l.start))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(active ? Theme.accent : .white.opacity(0.5))
                        .frame(width: 44, alignment: .leading)
                        .padding(.top, 2)
                    Text(l.text)
                        .font(.callout)
                        .lineSpacing(3)
                        .fontWeight(active ? .bold : .regular)
                        .foregroundStyle(active ? Theme.accent : .white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 4)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
