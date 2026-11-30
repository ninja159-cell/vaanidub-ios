import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject var state: AppState

    init() {
        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithOpaqueBackground()
        tabAppearance.backgroundColor = UIColor(red: 0.05, green: 0.06, blue: 0.08, alpha: 0.98)
        tabAppearance.shadowColor = UIColor(white: 1.0, alpha: 0.08)
        UITabBar.appearance().standardAppearance = tabAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabAppearance

        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithOpaqueBackground()
        navAppearance.backgroundColor = UIColor(red: 0.05, green: 0.06, blue: 0.08, alpha: 0.98)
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
                        .tabItem { Label("होम", systemImage: "house.fill") }
                        .tag(AppTab.home)

                    MyVideosView()
                        .tabItem { Label("मेरी वीडियो", systemImage: "film.stack.fill") }
                        .tag(AppTab.videos)

                    WebTabView()
                        .tabItem { Label("वेब", systemImage: "globe") }
                        .tag(AppTab.web)

                    SettingsView()
                        .tabItem { Label("सेटिंग", systemImage: "gearshape.fill") }
                        .tag(AppTab.settings)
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
            VStack(alignment: .leading, spacing: 22) {
                headerBar
                if !continueItems.isEmpty {
                    continueWatchingSection
                }
                primaryActionsSection
                linkCard
                if !recent.isEmpty {
                    recentSection
                }
                shareTipCard
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 28)
        }
        .background(Theme.deep.ignoresSafeArea())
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
    }

    // MARK: - Header + Quick Dub Language Pill

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 36))
                .foregroundStyle(Theme.accent)

            VStack(alignment: .leading, spacing: 3) {
                Text("VaaniDub")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
                Text("किसी भी भाषा का वीडियो, अपनी भाषा में")
                    .font(.footnote)
                    .lineSpacing(2)
                    .foregroundStyle(.white.opacity(0.68))
            }

            Spacer(minLength: 4)

            Menu {
                Picker("डब की भाषा", selection: $state.target) {
                    ForEach(DubLanguage.allCases) { l in
                        Text("\(l.name) — \(l.hindiName)").tag(l)
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "globe")
                        .font(.caption.weight(.bold))
                    Text(state.target.name)
                        .font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(Theme.card, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1))
            }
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

    // MARK: - Big Clear Primary Actions

    private var primaryActionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button { pickingFiles = true } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: "folder.fill.badge.plus")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("फाइल से चलाएँ")
                                .font(.headline)
                                .foregroundStyle(.white)
                            Text("MKV, MP4, AVI, MOV, WebM")
                                .font(.caption)
                                .lineSpacing(2)
                                .foregroundStyle(.white.opacity(0.65))
                                .lineLimit(1)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button { pickingPhotos = true } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        if importingPhotos {
                            ProgressView().tint(Theme.accent)
                                .frame(height: 24)
                        } else {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("कैमरा रोल")
                                .font(.headline)
                                .foregroundStyle(.white)
                            Text("फोन के वीडियो चुनें")
                                .font(.caption)
                                .lineSpacing(2)
                                .foregroundStyle(.white.opacity(0.65))
                                .lineLimit(1)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Link Play / Download Card

    private var linkCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("लिंक या YouTube से चलाएँ", systemImage: "link")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    state.selectedTab = .web
                } label: {
                    HStack(spacing: 4) {
                        Text("वेब ब्राउज़र")
                        Image(systemName: "arrow.right")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(minHeight: 36)
                }
            }

            HStack(spacing: 8) {
                TextField("YouTube, MP4/MKV/M3U8 या वेबसाइट लिंक", text: $link)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .focused($linkFocused)
                    .foregroundStyle(.white)
                    .onSubmit(submitLink)

                if !link.isEmpty {
                    Button { link = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.white.opacity(0.5))
                            .frame(width: 36, height: 36)
                    }
                }

                Button {
                    if let s = UIPasteboard.general.string { link = s }
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .foregroundStyle(Theme.accent)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Paste link")
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .frame(minHeight: 48)
            .background(Theme.deep, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(detectedYouTubeID != nil ? Theme.accent.opacity(0.6) : Theme.border, lineWidth: 1))

            if detectedYouTubeID != nil {
                HStack(spacing: 6) {
                    Image(systemName: "play.rectangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.accent)
                    Text("YouTube लिंक — विकल्प चुनें:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                }
            }

            HStack(spacing: 10) {
                Button(action: goWatchAndDub) {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                        Text("देखें और डब करें")
                            .fontWeight(.bold)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity, minHeight: 46)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .foregroundStyle(Theme.onAccent)
                .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button(action: downloadDirect) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down.circle.fill")
                        Text("डाउनलोड")
                            .fontWeight(.bold)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, detectedYouTubeID != nil ? 6 : 12)
                    .frame(maxWidth: detectedYouTubeID != nil ? .infinity : nil, minHeight: 46)
                }
                .buttonStyle(.bordered)
                .tint(Theme.accent)
                .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.border, lineWidth: 1))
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
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 13))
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
        .background(Theme.card.opacity(0.7), in: RoundedRectangle(cornerRadius: 14))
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
