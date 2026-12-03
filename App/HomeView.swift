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
        .alert("वाणीडब", isPresented: Binding(get: { state.banner != nil }, set: { if !$0 { state.banner = nil } })) {
            Button("ठीक है", role: .cancel) {}
        } message: {
            Text(state.banner ?? "")
        }
    }
}

struct HomeView: View {
    @EnvironmentObject var state: AppState
    @State private var link = ""
    @State private var pickingFiles = false
    @State private var pickingPhotos = false
    @State private var importingPhotos = false
    @FocusState private var linkFocused: Bool
    @State private var appeared = false
    @State private var previewSynth = AVSpeechSynthesizer()
    @State private var previewPCM = PCMPlayer()

    private var detectedYouTubeID: String? {
        LinkRouter.normalize(link).flatMap(LinkRouter.youtubeID)
    }

    @State private var pickingLanguage = false

    /// Home fits one screen (no scrolling): header, the live prism (it takes whatever height is
    /// left), title, the link card and one row of other ways to open a video. Continue-watching,
    /// recent videos and the share tip live in "मेरी वीडियो"; languages + voices open from the
    /// language button on the prism.
    var body: some View {
        GeometryReader { geo in
            let tight = geo.size.height < 600
            VStack(spacing: tight ? 10 : 14) {
                headerBar
                    .vdRise(0, shown: appeared)
                PrismHeroView(sourceLabel: "कोई भी भाषा", targetLabel: state.target.hindiName, outGlyphs: heroGlyphs,
                              onPickLanguage: { pickingLanguage = true })
                    .frame(minHeight: 120, maxHeight: 250)
                    .vdRise(1, shown: appeared)
                Text(tight ? "कोई भी वीडियो, अपनी भाषा में सुनें" : "कोई भी वीडियो,\nअपनी भाषा में सुनें")
                    .font(.system(size: tight ? 22 : 28, weight: .heavy))
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.center)
                    .lineSpacing(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity)
                    .fixedSize(horizontal: false, vertical: true)
                    .vdRise(2, shown: appeared)
                linkCard
                    .vdRise(3, shown: appeared)
                openFromRow
                    .vdRise(4, shown: appeared)
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 8)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .background(ConceptBackground())
        .onTapGesture { linkFocused = false }
        .sheet(isPresented: $pickingLanguage) {
            languageSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(Theme.deep)
        }
        .sheet(isPresented: $pickingFiles) {
            DocumentVideoPicker { urls in
                if let first = urls.first {
                    state.open(url: first, source: .files)
                }
                state.libraryVersion += 1
            }
        }
        .sheet(isPresented: $pickingPhotos) {
            CameraRollVideoPicker { importedURLs, errorMsg in
                importingPhotos = false
                state.libraryVersion += 1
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
        .onDisappear {
            previewSynth.stopSpeaking(at: .immediate)
            previewPCM.stop()
        }
    }

    /// Opened from the language button on the prism: which language the dub speaks, and its voice.
    private var languageSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("भाषा — डब किस भाषा में बोले")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.text)
            Text("वीडियो किसी भी भाषा में हो, डब इसी भाषा में बोला जाएगा।")
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
            languageSection
            Spacer(minLength: 0)
            Button { pickingLanguage = false } label: {
                Text("ठीक है")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Capsule().fill(Theme.primaryGradient))
            }
            .buttonStyle(PressScaleStyle(scale: 0.97))
        }
        .padding(20)
        .padding(.top, 8)
    }

    // MARK: - Header (logo, on-device status, settings)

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
            (Text("वाणी").foregroundStyle(Theme.text) + Text("डब").foregroundStyle(Theme.accent))
                .font(.system(size: 26, weight: .heavy))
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
                TextField("", text: $link, prompt: Text("यूट्यूब या वीडियो का लिंक").foregroundStyle(Theme.textTertiary))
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
                GlassPill(icon: "gauge.with.dots.needle.50percent", title: "\(speedText)× रफ़्तार", on: abs(state.videoSpeed - 1) > 0.01) {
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
        return n > 0 ? "\(max(1, Int((Double(n) / 1_048_576).rounded()))) एमबी" : "ऑफ़लाइन"
    }

    /// Who speaks: every offline voice (Hindi and English ones) for a Hindi or English dub —
    /// the voice and the language are separate choices. Japanese/Chinese use iPhone voices.
    private var voiceChoices: [VoiceChoice] {
        if state.target == .hi || state.target == .en {
            var out: [VoiceChoice] = [VoiceChoice(id: "", name: "अपने-आप", detail: "\(state.target.hindiName) की अपनी आवाज़")]
            for p in VoiceLibrary.allUsablePacks {
                for sp in p.speakers {
                    let parts = sp.name.components(separatedBy: " · ")
                    let name = parts.first ?? sp.name
                    var detail = parts.count > 1 ? parts[1] : ""
                    detail = detail.replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
                    out.append(VoiceChoice(id: sp.id, name: name, detail: detail.isEmpty ? "ऑफ़लाइन" : detail))
                }
            }
            if out.count > 1 { return out }
        }
        return VoiceCatalog.voices(for: state.target).prefix(4).map { v in
            VoiceChoice(id: v.identifier, name: v.name,
                        detail: [VoiceCatalog.genderName(v), VoiceCatalog.qualityName(v)].filter { !$0.isEmpty }.joined(separator: " • "))
        }
    }

    private func isSelectedVoice(_ id: String) -> Bool {
        let current = state.voiceIDs[state.target.rawValue] ?? ""
        return current == id      // "" = the "अपने-आप" card
    }

    private var languageSection: some View {
        VStack(alignment: .leading, spacing: 12) {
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

            Text("आवाज़ — कौन बोले")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Theme.text)
                .padding(.top, 6)
            Text(state.target == .hi || state.target == .en
                 ? "कोई भी आवाज़ चुनें — बोलेगी वही भाषा जो ऊपर चुनी है।"
                 : "\(state.target.hindiName) के लिए फ़ोन की अपनी आवाज़ें।")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
            let cards = voiceChoices
            if !cards.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(cards) { v in
                            voiceCard(v).frame(width: 168)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .scrollClipDisabled()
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
                Text(l.hindiName)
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
        if let pv = VoiceLibrary.resolve(id) ?? (id.isEmpty ? VoiceLibrary.defaultVoice(for: state.target) : nil) {
            let lang = state.target.rawValue
            Task { @MainActor in
                if let a = await pv.0.synthesize(text, sid: pv.1, speed: 1, lang: lang) {
                    _ = previewPCM.play(a.samples, sampleRate: a.sampleRate) {}
                }
            }
            return
        }
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(identifier: id) ?? VoiceCatalog.voices(for: state.target).first
        previewSynth.speak(u)
    }

    // MARK: - Other ways to open a video (one row of three tiles)

    private var openFromRow: some View {
        HStack(spacing: 10) {
            openTile(icon: "folder.fill", tint: Theme.accent, title: "फ़ाइल से") { pickingFiles = true }
            openTile(icon: "photo.on.rectangle.angled", tint: Color(hex: 0xB98CFF), title: "कैमरा रोल", loading: importingPhotos) { pickingPhotos = true }
            openTile(icon: "globe", tint: Theme.cyan, title: "वेब ब्राउज़र") { state.selectedTab = .web }
        }
    }

    private func openTile(icon: String, tint: Color, title: String, loading: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(tint.opacity(0.16))
                        .frame(width: 38, height: 38)
                    if loading {
                        ProgressView().tint(tint)
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(tint)
                    }
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 74)
            .vdGlass(18, fill: 0.05)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle(scale: 0.96))
        .accessibilityLabel(title)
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

struct ContinueWatchingCard: View {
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
