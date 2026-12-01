import AVFoundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject var state: AppState

    init() {
        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithTransparentBackground()
        UITabBar.appearance().standardAppearance = tabAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabAppearance

        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithOpaqueBackground()
        navAppearance.backgroundColor = UIColor(red: 0.039, green: 0.059, blue: 0.118, alpha: 0.98)
        navAppearance.shadowColor = UIColor(red: 0.66, green: 0.74, blue: 0.91, alpha: 0.12)
        navAppearance.titleTextAttributes = [.foregroundColor: UIColor.white]
        navAppearance.largeTitleTextAttributes = [.foregroundColor: UIColor.white]
        UINavigationBar.appearance().standardAppearance = navAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = navAppearance
    }

    var body: some View {
        ZStack {
            NavigationStack(path: $state.path) {
                TabView(selection: $state.selectedTab) {
                    HomeView()
                        .conceptTabContent(hidden: state.immersiveTab)
                        .tag(AppTab.home)

                    MyVideosView()
                        .conceptTabContent(hidden: state.immersiveTab)
                        .tag(AppTab.videos)

                    WebTabView()
                        .conceptTabContent(hidden: state.immersiveTab)
                        .tag(AppTab.web)

                    SettingsView()
                        .conceptTabContent(hidden: state.immersiveTab)
                        .tag(AppTab.settings)
                }
                .overlay(alignment: .bottom) {
                    if !state.immersiveTab {
                        ConceptTabBar(selected: $state.selectedTab)
                            .ignoresSafeArea(.keyboard, edges: .bottom)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .local(let url): UniversalPlayerView(url: url).id(url)
                    case .youtube(let id): YouTubeDubView(videoId: id).id(id)
                    case .web(let url): WebBrowserView(url: url).id(url)
                    case .download(let url): DownloadView(url: url).id(url)
                    }
                }
            }

            if let choiceVid = state.pendingYouTubeChoiceID {
                YouTubeChoiceOverlay(
                    videoId: choiceVid,
                    onWatchAndDub: {
                        state.openYouTubePlayer(choiceVid)
                    },
                    onDownload: {
                        state.presentYouTubeDownload(choiceVid)
                    },
                    onDismiss: {
                        state.pendingYouTubeChoiceID = nil
                    }
                )
                .zIndex(1000)
            }

            if let dlVid = state.activeYouTubeDownloadID {
                YouTubeDownloadOverlay(
                    videoId: dlVid,
                    onDismiss: {
                        state.activeYouTubeDownloadID = nil
                    }
                )
                .environmentObject(state)
                .zIndex(1001)
            }
        }
        .animation(.interactiveSpring(response: 0.35, dampingFraction: 0.85), value: state.pendingYouTubeChoiceID)
        .animation(.interactiveSpring(response: 0.35, dampingFraction: 0.85), value: state.activeYouTubeDownloadID)
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
        .task {
            let m = state.model.rawValue
            if Transcriber.downloadedFolder(m) != nil {
                Task.detached(priority: .utility) { try? await Transcriber.shared.load(model: m) }
            }
        }
        .alert("VaaniDub", isPresented: Binding(get: { state.banner != nil }, set: { if !$0 { state.banner = nil } })) {
            Button("ठीक है", role: .cancel) {}
        } message: {
            Text(state.banner ?? "")
        }
    }
}

struct HomeView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var progressStore = WatchProgressStore.shared
    @State private var link = ""
    @State private var pickingFiles = false
    @State private var pickingPhotos = false
    @State private var importingPhotos = false
    @State private var recent: [URL] = []
    @FocusState private var linkFocused: Bool
    @State private var appeared = false
    @State private var previewSynth = AVSpeechSynthesizer()
    @State private var previewPCM = PCMPlayer()

    private var detectedYouTubeID: String? {
        LinkRouter.normalize(link).flatMap(LinkRouter.youtubeID)
    }

    private struct ContinueWatchingItem: Identifiable {
        var id: URL { url }
        let url: URL
        let entry: WatchProgressEntry
    }

    private var continueItems: [ContinueWatchingItem] {
        progressStore.continueWatching(from: recent).map { ContinueWatchingItem(url: $0.url, entry: $0.entry) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerBar
                    .vdRise(0, shown: appeared)
                PrismHeroView(sourceLabel: heroSource, targetLabel: state.target.name, outGlyphs: heroGlyphs)
                    .vdRise(1, shown: appeared)
                Text("कोई भी वीडियो,\nअपनी भाषा में सुनें")
                    .font(.system(size: 30, weight: .heavy))
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
                    .vdRise(2, shown: appeared)
                linkCard
                    .vdRise(3, shown: appeared)
                if !continueItems.isEmpty {
                    continueWatchingSection
                        .vdRise(4, shown: appeared)
                }
                languageSection
                    .vdRise(5, shown: appeared)
                openFromSection
                    .vdRise(6, shown: appeared)
                if !recent.isEmpty {
                    recentSection
                }
                shareTipCard
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(ConceptBackground())
        .sheet(isPresented: $pickingFiles) {
            DocumentVideoPicker { urls in
                if let first = urls.first {
                    state.open(url: first, source: .files)
                }
                recent = VideoLibrary.list()
            }
        }
        .sheet(isPresented: $pickingPhotos) {
            CameraRollVideoPicker { importedURLs, errorMsg in
                importingPhotos = false
                state.libraryVersion += 1
                recent = VideoLibrary.list()
                if let errorMsg {
                    state.banner = errorMsg
                } else if let first = importedURLs.first {
                    state.path.append(.local(first))
                }
            } onStartImport: {
                importingPhotos = true
            }
        }
        .onAppear {
            recent = VideoLibrary.list()
            if !appeared { appeared = true }
            if state.pendingOpenFilePicker {
                state.pendingOpenFilePicker = false
                pickingFiles = true
            }
        }
        .onChange(of: state.pendingOpenFilePicker) { _, want in
            if want {
                state.pendingOpenFilePicker = false
                pickingFiles = true
            }
        }
        .onChange(of: state.libraryVersion) { _, _ in
            recent = VideoLibrary.list()
        }
        .onDisappear {
            previewSynth.stopSpeaking(at: .immediate)
            previewPCM.stop()
        }
    }

    // MARK: - Header (logo, on-device status, settings)

    private var heroSource: String { state.target == .en ? "AUTO" : "EN" }

    private var heroGlyphs: [String] {
        switch state.target {
        case .hi: return ["अ", "हिं", "व", "नी", "दी", "भा"]
        case .en: return ["A", "Hi", "b", "C", "D", "E"]
        case .ja: return ["あ", "日", "い", "本", "語", "う"]
        case .zh: return ["中", "你", "文", "好", "语", "音"]
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 10) {
            WaveLogo(height: 22)
            (Text("Vaani").foregroundStyle(Theme.text) + Text("Dub").foregroundStyle(Theme.accent))
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 6)
            OnDevicePill()
            Button {
                state.selectedTab = .settings
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 44, height: 44)
                    .vdGlassCircle()
            }
            .buttonStyle(PressScaleStyle())
            .accessibilityLabel("सेटिंग")
        }
    }

    // MARK: - Continue Watching ("देखना जारी रखें")

    private var continueWatchingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("देखना जारी रखें", systemImage: "play.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Text("\(continueItems.count)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.55))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(continueItems.prefix(10))) { item in
                        ContinueWatchingCard(
                            url: item.url,
                            entry: item.entry,
                            onResume: {
                                state.path.append(.local(item.url))
                            },
                            onPlayFromStart: {
                                WatchProgressStore.shared.remove(for: item.url)
                                state.path.append(.local(item.url))
                            },
                            onRemoveProgress: {
                                WatchProgressStore.shared.remove(for: item.url)
                            },
                            onDeleteFile: {
                                VideoLibrary.delete(item.url)
                                recent = VideoLibrary.list()
                                state.libraryVersion += 1
                            }
                        )
                    }
                }
            }
        }
    }

    // MARK: - Link card (paste, watch & dub, download, Hinglish, speed)

    private var speedText: String {
        switch state.videoSpeed {
        case 1.0: return "1.0"
        case 1.5: return "1.5"
        default: return String(format: "%g", state.videoSpeed)
        }
    }

    private var linkCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: detectedYouTubeID != nil ? "play.rectangle.fill" : "link")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(detectedYouTubeID != nil ? Color(hex: 0xFF4D4D) : Theme.textTertiary)
                    .contentTransition(.symbolEffect(.replace))
                TextField("", text: $link, prompt: Text("YouTube या वीडियो का लिंक").foregroundStyle(Theme.textTertiary))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .focused($linkFocused)
                    .foregroundStyle(Theme.text)
                    .font(.system(size: 16))
                    .onSubmit(submitLink)

                if !link.isEmpty {
                    Button { link = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Theme.textTertiary)
                            .frame(width: 32, height: 40)
                    }
                    .accessibilityLabel("लिंक हटाएँ")
                }

                Button {
                    if let s = UIPasteboard.general.string {
                        withAnimation(.spring(response: 0.3)) { link = s.trimmingCharacters(in: .whitespacesAndNewlines) }
                    }
                } label: {
                    Text("पेस्ट")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .frame(height: 40)
                        .background(Capsule().fill(Theme.primaryGradient))
                        .shadow(color: Theme.accent.opacity(0.5), radius: 8)
                }
                .buttonStyle(PressScaleStyle())
                .accessibilityLabel("लिंक पेस्ट करें")
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .frame(height: 52)
            .background(Color.black.opacity(0.22), in: Capsule())
            .overlay(Capsule().strokeBorder(detectedYouTubeID != nil ? Theme.accent.opacity(0.75) : Theme.rim, lineWidth: 1))
            .animation(.easeOut(duration: 0.2), value: detectedYouTubeID != nil)

            HStack(spacing: 10) {
                Button(action: goWatchAndDub) {
                    PrimaryGlowLabel(icon: "play.fill", title: "देखें और डब करें")
                }
                .buttonStyle(PressScaleStyle(scale: 0.97))

                Button(action: downloadDirect) {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .frame(width: 56, height: 56)
                        .vdGlassCircle(fill: 0.09)
                }
                .buttonStyle(PressScaleStyle())
                .accessibilityLabel("डाउनलोड करें")
            }

            HStack(spacing: 10) {
                GlassPill(icon: "character.bubble", title: "हिंग्लिश", on: state.hinglish) {
                    withAnimation(.spring(response: 0.3)) { state.hinglish.toggle() }
                }
                GlassPill(icon: "gauge.with.dots.needle.50percent", title: "\(speedText)x स्पीड", on: abs(state.videoSpeed - 1) > 0.01) {
                    withAnimation(.spring(response: 0.3)) { state.cycleVideoSpeed() }
                }
            }
        }
        .padding(14)
        .vdGlass(28)
    }

    // MARK: - Listening language + voices

    private struct VoiceChoice: Identifiable {
        let id: String
        let name: String
        let detail: String
    }

    private static func sizeText(_ url: URL) -> String {
        let n = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        return n > 0 ? "\(max(1, Int((Double(n) / 1_048_576).rounded()))) MB" : "ऑफ़लाइन"
    }

    private var voiceChoices: [VoiceChoice] {
        if state.target == .hi {
            var out: [VoiceChoice] = []
            func add(_ pack: String, _ sid: Int, _ name: String, _ gender: String) {
                guard out.count < 2, let p = VoiceLibrary.pack(pack), p.speakers.contains(where: { $0.sid == sid }) else { return }
                let id = "pack:\(pack):\(sid)"
                guard !out.contains(where: { $0.id == id }) else { return }
                out.append(VoiceChoice(id: id, name: name, detail: "\(gender) • \(Self.sizeText(p.model))"))
            }
            add("pratham", 0, "प्रथम", "पुरुष")
            add("vaani", 3, "वाणी", "महिला")
            add("rohan", 0, "रोहन", "पुरुष")
            add("vaani", 0, "वाणी", "पुरुष")
            if !out.isEmpty { return out }
        }
        return VoiceCatalog.voices(for: state.target).prefix(2).map { v in
            VoiceChoice(id: v.identifier, name: v.name,
                        detail: [VoiceCatalog.genderName(v), VoiceCatalog.qualityName(v)].filter { !$0.isEmpty }.joined(separator: " • "))
        }
    }

    private func isSelectedVoice(_ id: String) -> Bool {
        let current = state.voiceIDs[state.target.rawValue] ?? ""
        if !current.isEmpty { return current == id }
        if state.target == .hi, let d = VoiceLibrary.defaultNarrator { return id == "pack:\(d.0.name):\(d.1)" }
        return VoiceCatalog.voices(for: state.target).first?.identifier == id
    }

    private var languageSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("सुनने की भाषा")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.text)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(DubLanguage.allCases) { l in
                        languageChip(l)
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 2)
            }
            .scrollClipDisabled()

            let cards = voiceChoices
            if !cards.isEmpty {
                HStack(spacing: 10) {
                    ForEach(cards) { v in
                        voiceCard(v)
                    }
                }
            }
        }
    }

    private func languageChip(_ l: DubLanguage) -> some View {
        let on = state.target == l
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { state.target = l }
        } label: {
            HStack(spacing: 8) {
                Text(l.name)
                    .font(.system(size: 16, weight: .semibold))
                if on {
                    MiniWaveform(color: .white, bars: 4, height: 14)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .foregroundStyle(on ? Color.white : Theme.textSecondary)
            .padding(.horizontal, 18)
            .frame(height: 44)
            .background {
                if on {
                    Capsule().fill(Theme.primaryGradient)
                        .shadow(color: Theme.accent.opacity(0.55), radius: 12, y: 4)
                }
            }
            .modifier(VDGlass(shape: Capsule(), fill: on ? 0 : 0.06, highlight: !on))
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func voiceCard(_ v: VoiceChoice) -> some View {
        let on = isSelectedVoice(v.id)
        return Button { selectVoice(v.id) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(v.name)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(v.detail)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                ZStack {
                    if on {
                        MiniWaveform(color: Theme.cyan, bars: 5, height: 20)
                            .transition(.scale.combined(with: .opacity))
                    } else {
                        Circle()
                            .strokeBorder(Theme.rim, lineWidth: 2)
                            .frame(width: 34, height: 34)
                            .overlay(Image(systemName: "play.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.accent))
                    }
                }
                .frame(width: 38)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 72)
            .vdGlass(20, fill: on ? 0.10 : 0.05)
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.accent.opacity(on ? 0.8 : 0), lineWidth: 1.2))
            .shadow(color: Theme.accent.opacity(on ? 0.22 : 0), radius: 12)
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("\(v.name), \(v.detail)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func selectVoice(_ id: String) {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { state.voiceIDs[state.target.rawValue] = id }
        previewSynth.stopSpeaking(at: .immediate)
        previewPCM.stop()
        let samples: [DubLanguage: String] = [
            .hi: "नमस्ते दोस्तों, आज हम एक नई कहानी शुरू करते हैं।",
            .en: "Hello friends, today we begin a new story.",
            .ja: "みなさん、こんにちは。今日は新しい物語を始めます。",
            .zh: "朋友们好，今天我们开始一个新的故事。",
        ]
        let text = samples[state.target] ?? ""
        if state.target == .hi, let pv = VoiceLibrary.resolve(id) {
            Task { @MainActor in
                if let a = await pv.0.synthesize(text, sid: pv.1, speed: 1) {
                    _ = previewPCM.play(a.samples, sampleRate: a.sampleRate) {}
                }
            }
            return
        }
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(identifier: id) ?? VoiceCatalog.voices(for: state.target).first
        previewSynth.speak(u)
    }

    // MARK: - Other ways to open a video

    private var openFromSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("या यहाँ से खोलें")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.text)
            VStack(spacing: 0) {
                openRow(icon: "folder.fill", tint: Theme.accent, title: "फ़ाइल से चलाएँ", sub: "MKV, MP4, AVI, MOV, WebM") {
                    pickingFiles = true
                }
                Rectangle().fill(Theme.border).frame(height: 1).padding(.leading, 70)
                openRow(icon: "photo.on.rectangle.angled", tint: Color(hex: 0xB98CFF), title: "कैमरा रोल", sub: "फ़ोन के वीडियो चुनें", loading: importingPhotos) {
                    pickingPhotos = true
                }
                Rectangle().fill(Theme.border).frame(height: 1).padding(.leading, 70)
                openRow(icon: "globe", tint: Theme.cyan, title: "वेब ब्राउज़र", sub: "किसी भी साइट की वीडियो लाइव डब करें") {
                    state.selectedTab = .web
                }
            }
            .vdGlass(22)
        }
    }

    private func openRow(icon: String, tint: Color, title: String, sub: String, loading: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(tint.opacity(0.16))
                        .frame(width: 42, height: 42)
                    if loading {
                        ProgressView().tint(tint)
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(tint)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(sub)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle(scale: 0.98))
    }

    // MARK: - Recent Videos Preview

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("हाल के वीडियो")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    state.selectedTab = .videos
                } label: {
                    HStack(spacing: 4) {
                        Text("सभी देखें (\(recent.count))")
                        Image(systemName: "chevron.right")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(minHeight: 44)
                }
            }

            VStack(spacing: 8) {
                ForEach(recent.prefix(5), id: \.self) { u in
                    Button { state.path.append(.local(u)) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "play.rectangle.fill")
                                .font(.title3)
                                .foregroundStyle(Theme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(u.deletingPathExtension().lastPathComponent)
                                    .font(.subheadline.weight(.medium))
                                    .lineSpacing(2)
                                    .lineLimit(1)
                                    .foregroundStyle(.white)
                                if let e = progressStore.entry(for: u), e.position >= 3, !e.isCompleted {
                                    Text("\(LocalDubSession.clock(e.position)) से आगे जारी रखें")
                                        .font(.caption2)
                                        .foregroundStyle(Theme.accent)
                                } else {
                                    Text(VideoMetadataCache.quickSizeText(u))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                            }
                            Spacer()
                            FormatBadge(ext: u.pathExtension)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 54)
                        .vdGlass(16, fill: 0.05)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            VideoLibrary.delete(u)
                            recent = VideoLibrary.list()
                            state.libraryVersion += 1
                        } label: { Label("हटाएँ", systemImage: "trash") }
                    }
                }
            }
        }
    }

    private var shareTipCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "square.and.arrow.down")
                .font(.title3)
                .foregroundStyle(Theme.accent)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text("Telegram या Files से सीधा खोलें")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text("किसी भी MKV / MP4 / AVI पर Share (⤴︎) → “Open in VaaniDub” चुनें — वीडियो अपने-आप खुलेगा और “मेरी वीडियो” में सेव रहेगा।")
                    .font(.caption)
                    .lineSpacing(3)
                    .foregroundStyle(.white.opacity(0.68))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .vdGlass(18, fill: 0.04)
    }

    private func submitLink() {
        linkFocused = false
        guard let url = LinkRouter.normalize(link) else {
            state.banner = "यह लिंक समझ नहीं आया। पूरा लिंक डालें (https://…)"
            return
        }
        if let yt = LinkRouter.youtubeID(url) {
            state.presentYouTubeChoice(yt)
            return
        }
        if let r = LinkRouter.route(for: url) { state.path.append(r) }
    }

    private func goWatchAndDub() {
        if link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            linkFocused = true
            return
        }
        linkFocused = false
        guard let url = LinkRouter.normalize(link) else {
            state.banner = "यह लिंक समझ नहीं आया। पूरा लिंक डालें (https://…)"
            return
        }
        if let yt = LinkRouter.youtubeID(url) {
            state.openYouTubePlayer(yt)
            return
        }
        if let r = LinkRouter.route(for: url) { state.path.append(r) }
    }

    private func downloadDirect() {
        if link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            linkFocused = true
            return
        }
        linkFocused = false
        guard let url = LinkRouter.normalize(link) else {
            state.banner = "यह लिंक समझ नहीं आया। पूरा लिंक डालें (https://…)"
            return
        }
        if let yt = LinkRouter.youtubeID(url) {
            state.presentYouTubeDownload(yt)
            return
        }
        state.path.append(.download(url))
    }
}

// MARK: - Continue Watching Card

private struct ContinueWatchingCard: View {
    let url: URL
    let entry: WatchProgressEntry
    let onResume: () -> Void
    let onPlayFromStart: () -> Void
    let onRemoveProgress: () -> Void
    let onDeleteFile: () -> Void
    @State private var meta: VideoItemMeta?

    var body: some View {
        Button(action: onResume) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottom) {
                    VideoThumbnailView(url: url, meta: meta)
                        .frame(width: 204, height: 114)
                        .clipped()

                    LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .center, endPoint: .bottom)
                        .frame(height: 52)

                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Theme.accent)
                            Text(resumeLabel)
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer(minLength: 0)
                            FormatBadge(ext: url.pathExtension)
                        }
                        .padding(.horizontal, 8)

                        // Progress bar
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.white.opacity(0.24))
                                Rectangle()
                                    .fill(Theme.accent)
                                    .frame(width: max(4, g.size.width * effectiveProgress))
                            }
                        }
                        .frame(height: 3.5)
                    }
                }
                .frame(width: 204, height: 114)
                .clipShape(RoundedRectangle(cornerRadius: 12))

                Text(url.deletingPathExtension().lastPathComponent)
                    .font(.footnote.weight(.semibold))
                    .lineSpacing(2)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(width: 204, alignment: .leading)
            }
            .padding(10)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(Theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onResume) {
                Label("जारी रखें (\(LocalDubSession.clock(entry.position)))", systemImage: "play.fill")
            }
            Button(action: onPlayFromStart) {
                Label("शुरू से चलाएँ (0:00)", systemImage: "arrow.counterclockwise")
            }
            Button(action: onRemoveProgress) {
                Label("जारी सूची से हटाएँ", systemImage: "xmark.circle")
            }
            Button(role: .destructive, action: onDeleteFile) {
                Label("फाइल हटाएँ", systemImage: "trash")
            }
        }
        .task(id: url) {
            meta = await VideoMetadataCache.shared.load(for: url)
        }
    }

    private var effectiveProgress: Double {
        if entry.duration > 0 { return entry.progressFraction }
        if let d = meta?.durationSeconds, d > 0 {
            return min(1, max(0, entry.position / d))
        }
        return 0.15
    }

    private var resumeLabel: String {
        let posStr = LocalDubSession.clock(entry.position)
        let totalDur = entry.duration > 0 ? entry.duration : (meta?.durationSeconds ?? 0)
        if totalDur > 0 {
            return "\(posStr) / \(LocalDubSession.clock(totalDur))"
        }
        return "\(posStr) से आगे"
    }
}
