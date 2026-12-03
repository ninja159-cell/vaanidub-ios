import AVFoundation
import Photos
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum VideoSortOrder: String, CaseIterable, Identifiable {
    case dateNewest
    case dateOldest
    case nameAZ
    case nameZA
    case sizeLargest
    case sizeSmallest

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dateNewest: return "तारीख (नया पहले)"
        case .dateOldest: return "तारीख (पुराना पहले)"
        case .nameAZ: return "नाम (A → Z)"
        case .nameZA: return "नाम (Z → A)"
        case .sizeLargest: return "साइज़ (बड़ा पहले)"
        case .sizeSmallest: return "साइज़ (छोटा पहले)"
        }
    }

    var shortLabel: String {
        switch self {
        case .dateNewest, .dateOldest: return "तारीख"
        case .nameAZ, .nameZA: return "नाम"
        case .sizeLargest, .sizeSmallest: return "साइज़"
        }
    }
}

struct MyVideosView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var progressStore = WatchProgressStore.shared
    @AppStorage("videosGridMode") private var gridMode = false
    @AppStorage("videosSortOrder") private var sortOrder: VideoSortOrder = .dateNewest
    @AppStorage("videosGroupByFolder") private var groupByFolder = false

    @State private var files: [URL] = []
    @State private var searchText = ""
    @State private var showLinkSheet = false
    @State private var downloadLink = ""
    @FocusState private var downloadFocused: Bool
    @State private var showDocumentPicker = false
    @State private var showPhotoPicker = false
    @State private var importing = false
    @State private var shareItem: ShareableURL?

    private var detectedLinkYouTubeID: String? {
        LinkRouter.normalize(downloadLink).flatMap(LinkRouter.youtubeID)
    }

    // Optional live camera-roll recordings section when Photo Library access is granted
    @State private var photoAuth: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var cameraAssets: [PHAsset] = []

    private var sortedFilteredFiles: [URL] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = q.isEmpty
            ? files
            : files.filter {
                $0.lastPathComponent.localizedCaseInsensitiveContains(q)
                    || VideoLibrary.sourceFolderName(for: $0).localizedCaseInsensitiveContains(q)
            }
        return base.sorted { a, b in
            switch sortOrder {
            case .dateNewest:
                return Self.fileDate(a) > Self.fileDate(b)
            case .dateOldest:
                return Self.fileDate(a) < Self.fileDate(b)
            case .nameAZ:
                return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
            case .nameZA:
                return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedDescending
            case .sizeLargest:
                return Self.fileBytes(a) > Self.fileBytes(b)
            case .sizeSmallest:
                return Self.fileBytes(a) < Self.fileBytes(b)
            }
        }
    }

    private struct VideoFolderSection: Identifiable {
        var id: String { folder.isEmpty ? "__all__" : folder }
        let folder: String
        let items: [URL]
    }

    private var groupedSections: [VideoFolderSection] {
        let list = sortedFilteredFiles
        if !groupByFolder {
            return [VideoFolderSection(folder: "", items: list)]
        }
        var order: [String] = []
        var map: [String: [URL]] = [:]
        for u in list {
            let folder = VideoLibrary.sourceFolderName(for: u)
            if map[folder] == nil { order.append(folder) }
            map[folder, default: []].append(u)
        }
        return order.map { VideoFolderSection(folder: $0, items: map[$0] ?? []) }
    }

    var body: some View {
        VStack(spacing: 0) {
            topHeaderArea
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 10)
                .background(Theme.deep)

            if sortedFilteredFiles.isEmpty && cameraAssets.isEmpty {
                ScrollView {
                    VStack(spacing: 18) {
                        emptyStateView
                        cameraRollAccessCard
                        shareTip
                    }
                    .padding(18)
                }
                .refreshable { reload() }
            } else if gridMode {
                gridContent
            } else {
                listContent
            }
        }
        .background(Theme.deep.ignoresSafeArea())
        .sheet(isPresented: $showDocumentPicker) {
            DocumentVideoPicker { pickedURLs in
                handlePickedDocuments(pickedURLs)
            }
        }
        .sheet(isPresented: $showPhotoPicker) {
            CameraRollVideoPicker { importedURLs, errorMsg in
                importing = false
                state.libraryVersion += 1
                reload()
                if let errorMsg {
                    state.banner = errorMsg
                } else if importedURLs.count == 1, let only = importedURLs.first {
                    state.path.append(.local(only))
                }
            } onStartImport: {
                importing = true
            }
        }
        .sheet(item: $shareItem) { item in
            ActivityShareSheet(items: [item.url])
        }
        .onAppear {
            reload()
            refreshCameraRollIfAuthorized()
            if state.pendingDownloadPrompt {
                state.pendingDownloadPrompt = false
                showLinkSheet = true
                downloadFocused = true
            }
        }
        .onChange(of: state.pendingDownloadPrompt) { _, want in
            if want {
                state.pendingDownloadPrompt = false
                withAnimation(.easeOut(duration: 0.18)) { showLinkSheet = true }
                downloadFocused = true
            }
        }
        .onChange(of: state.libraryVersion) { _, _ in
            reload()
        }
    }

    // MARK: - Top Header, Search, Sort & Group Controls

    private var topHeaderArea: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("मेरी वीडियो")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.white)
                    Text("\(files.count) सेव किए वीडियो · डब भाषा: \(state.target.hindiName)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.65))
                }
                Spacer()

                // Add Menu (Files, Camera Roll, Link Download)
                Menu {
                    Button { showDocumentPicker = true } label: {
                        Label("फाइल से जोड़ें (MKV, MP4…)", systemImage: "folder.badge.plus")
                    }
                    Button { showPhotoPicker = true } label: {
                        Label("कैमरा रोल से चुनें", systemImage: "photo.on.rectangle.angled")
                    }
                    Button { withAnimation(.easeOut(duration: 0.18)) { showLinkSheet.toggle() } } label: {
                        Label("लिंक से डाउनलोड करें", systemImage: "arrow.down.circle")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(Theme.onAccent)
                        .frame(width: 44, height: 44)
                        .background(Theme.accent, in: Circle())
                }
                .accessibilityLabel("वीडियो जोड़ें")

                // Grid / List Toggle
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { gridMode.toggle() }
                } label: {
                    Image(systemName: gridMode ? "list.bullet" : "square.grid.2x2")
                        .font(.headline)
                        .foregroundStyle(Theme.accent)
                        .frame(width: 44, height: 44)
                        .background(Theme.card, in: Circle())
                }
                .accessibilityLabel(gridMode ? "सूची में देखें" : "ग्रिड में देखें")
            }

            if showLinkSheet {
                linkDownloadBar
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // Search + Sort + Folder Grouping Row
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.55))
                    TextField("खोजें (नाम या फॉर्मैट)…", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.subheadline)
                        .foregroundStyle(.white)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.white.opacity(0.55))
                                .frame(width: 36, height: 36)
                        }
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 4)
                .frame(minHeight: 44)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))

                // Sort Menu
                Menu {
                    Picker("क्रम (Sort)", selection: $sortOrder) {
                        ForEach(VideoSortOrder.allCases) { opt in
                            Text(opt.title).tag(opt)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.caption.weight(.bold))
                        Text(sortOrder.shortLabel)
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                }

                // Group by Source Folder Toggle
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { groupByFolder.toggle() }
                } label: {
                    Image(systemName: groupByFolder ? "folder.fill" : "folder")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(groupByFolder ? Theme.onAccent : .white.opacity(0.85))
                        .frame(width: 44, height: 44)
                        .background(groupByFolder ? Theme.accent : Theme.card, in: RoundedRectangle(cornerRadius: 12))
                }
                .accessibilityLabel("फ़ोल्डर अनुसार समूह")
            }

            if importing {
                HStack(spacing: 10) {
                    ProgressView().tint(Theme.accent)
                    Text("वीडियो जोड़ा जा रहा है…")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var linkDownloadBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("YouTube, MP4, MKV या M3U8 लिंक…", text: $downloadLink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .focused($downloadFocused)
                    .onSubmit(submitLinkFromBar)
                    .font(.footnote)
                    .foregroundStyle(.white)
                Button {
                    if let s = UIPasteboard.general.string { downloadLink = s }
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .foregroundStyle(Theme.accent)
                        .frame(width: 40, height: 40)
                }
                if detectedLinkYouTubeID == nil {
                    Button(action: startLinkDownload) {
                        Text("डाउनलोड")
                            .font(.footnote.weight(.bold))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 38)
                            .background(
                                downloadLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? Theme.elevated : Theme.accent,
                                in: RoundedRectangle(cornerRadius: 9)
                            )
                            .foregroundStyle(
                                downloadLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? .white.opacity(0.5) : Theme.onAccent
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(downloadLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if let yt = detectedLinkYouTubeID {
                HStack(spacing: 8) {
                    Button {
                        downloadFocused = false
                        downloadLink = ""
                        showLinkSheet = false
                        state.openYouTubePlayer(yt)
                    } label: {
                        Label("देखें और डब करें", systemImage: "play.fill")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .foregroundStyle(Theme.onAccent)

                    Button {
                        downloadFocused = false
                        downloadLink = ""
                        showLinkSheet = false
                        state.presentYouTubeDownload(yt)
                    } label: {
                        Label("डाउनलोड", systemImage: "arrow.down.circle.fill")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.accent)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - List Content (Native iOS Swipe-to-Delete & Swipe-to-Share)

    // "देखना जारी रखें" (moved here from Home so Home fits one screen)
    private var continueEntries: [(url: URL, entry: WatchProgressEntry)] {
        searchText.isEmpty ? progressStore.continueWatching(from: files).map { ($0.url, $0.entry) } : []
    }

    private var continueStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("देखना जारी रखें", systemImage: "play.circle.fill")
                .font(.headline)
                .foregroundStyle(.white)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(continueEntries.prefix(10)), id: \.url) { item in
                        ContinueWatchingCard(
                            url: item.url,
                            entry: item.entry,
                            onResume: { state.path.append(.local(item.url)) },
                            onPlayFromStart: {
                                WatchProgressStore.shared.remove(for: item.url)
                                state.path.append(.local(item.url))
                            },
                            onRemoveProgress: { WatchProgressStore.shared.remove(for: item.url) },
                            onDeleteFile: { deleteVideo(item.url) }
                        )
                    }
                }
            }
        }
    }

    private var shareTip: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "square.and.arrow.down")
                .font(.title3)
                .foregroundStyle(Theme.accent)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text("टेलीग्राम या फ़ाइल्स से सीधा खोलें")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text("किसी भी वीडियो फ़ाइल पर शेयर (⤴︎) दबाएँ और “VaaniDub में खोलें” चुनें — वीडियो अपने-आप खुलेगा और यहाँ सेव रहेगा।")
                    .font(.caption)
                    .lineSpacing(3)
                    .foregroundStyle(.white.opacity(0.68))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .vdGlass(18, fill: 0.04)
    }

    private var listContent: some View {
        List {
            if !continueEntries.isEmpty {
                continueStrip
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 6, leading: 18, bottom: 10, trailing: 18))
            }
            if sortedFilteredFiles.isEmpty {
                emptyStateView
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 18, bottom: 8, trailing: 18))
            } else {
                ForEach(groupedSections) { section in
                    Section {
                        ForEach(section.items, id: \.self) { url in
                            VideoListRow(
                                url: url,
                                progress: progressStore.entry(for: url),
                                showFolderTag: !groupByFolder,
                                onTap: { state.path.append(.local(url)) },
                                onShare: { shareItem = ShareableURL(url: url) },
                                onDelete: { deleteVideo(url) }
                            )
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 5, leading: 18, bottom: 5, trailing: 18))
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    deleteVideo(url)
                                } label: {
                                    Label("हटाएँ", systemImage: "trash.fill")
                                }
                                Button {
                                    shareItem = ShareableURL(url: url)
                                } label: {
                                    Label("शेयर", systemImage: "square.and.arrow.up")
                                }
                                .tint(Theme.accent)
                            }
                            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                Button {
                                    shareItem = ShareableURL(url: url)
                                } label: {
                                    Label("शेयर", systemImage: "square.and.arrow.up")
                                }
                                .tint(Theme.accent)
                            }
                        }
                    } header: {
                        if !section.folder.isEmpty {
                            folderHeader(name: section.folder, count: section.items.count)
                                .textCase(nil)
                        }
                    }
                }
            }

            // Camera roll section at bottom
            Section {
                if photoAuth == .authorized || photoAuth == .limited {
                    ForEach(cameraAssets, id: \.localIdentifier) { asset in
                        CameraAssetRow(asset: asset) { openCameraAsset(asset) }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 5, leading: 18, bottom: 5, trailing: 18))
                    }
                } else {
                    cameraRollAccessCard
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 8, leading: 18, bottom: 16, trailing: 18))
                }
            } header: {
                HStack {
                    Text("कैमरा रोल रिकॉर्डिंग")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    Button("चुनें…") { showPhotoPicker = true }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                }
                .textCase(nil)
                .padding(.top, 8)
            }

            shareTip
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 8, leading: 18, bottom: 16, trailing: 18))
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { reload() }
    }

    // MARK: - Grid Content

    private var gridContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !continueEntries.isEmpty { continueStrip }
                if sortedFilteredFiles.isEmpty {
                    emptyStateView
                } else {
                    ForEach(groupedSections) { section in
                        VStack(alignment: .leading, spacing: 10) {
                            if !section.folder.isEmpty {
                                folderHeader(name: section.folder, count: section.items.count)
                            }
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                                ForEach(section.items, id: \.self) { url in
                                    VideoGridCard(
                                        url: url,
                                        progress: progressStore.entry(for: url),
                                        onTap: { state.path.append(.local(url)) },
                                        onShare: { shareItem = ShareableURL(url: url) },
                                        onDelete: { deleteVideo(url) }
                                    )
                                }
                            }
                        }
                    }
                }

                cameraRollGridFooter
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 28)
        }
        .refreshable { reload() }
    }

    private func folderHeader(name: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "folder.fill")
                .font(.caption)
                .foregroundStyle(Theme.accent)
            Text(name)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
            Text("(\(count))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
            Spacer()
        }
        .padding(.vertical, 4)
    }

    // MARK: - Clear Empty State with Action

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Image(systemName: searchText.isEmpty ? "film.stack" : "magnifyingglass")
                .font(.system(size: 40))
                .foregroundStyle(Theme.accent)

            Text(searchText.isEmpty ? "अभी कोई वीडियो सेव नहीं है" : "कोई मिलता-जुलता वीडियो नहीं मिला")
                .font(.headline)
                .foregroundStyle(.white)

            Text(searchText.isEmpty
                 ? "MKV, MP4, AVI, MOV, TS, WebM — किसी भी फॉर्मैट का वीडियो जोड़ें और तुरंत अपनी भाषा में सुनें।"
                 : "“\(searchText)” नाम का कोई वीडियो नहीं मिला।")
                .font(.footnote)
                .lineSpacing(3)
                .foregroundStyle(.white.opacity(0.68))
                .multilineTextAlignment(.center)

            if searchText.isEmpty {
                HStack(spacing: 10) {
                    Button { showDocumentPicker = true } label: {
                        Label("फाइल चुनें", systemImage: "folder.badge.plus")
                            .font(.subheadline.weight(.bold))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .foregroundStyle(Theme.onAccent)

                    Button { showPhotoPicker = true } label: {
                        Label("कैमरा रोल", systemImage: "photo.on.rectangle")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.accent)
                }
                .padding(.top, 4)
            } else {
                Button {
                    searchText = ""
                } label: {
                    Text("खोज साफ़ करें")
                        .font(.subheadline.weight(.bold))
                        .padding(.horizontal, 18)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .foregroundStyle(Theme.onAccent)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.border, lineWidth: 1))
    }

    private var cameraRollAccessCard: some View {
        Button { requestPhotoAccess() } label: {
            HStack(spacing: 12) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.title3)
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("कैमरा रोल के वीडियो यहाँ दिखाएँ")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("अनुमति दें या ऊपर + बटन से बिना पूरी अनुमति के एक वीडियो चुनें")
                        .font(.caption)
                        .lineSpacing(2)
                        .foregroundStyle(.white.opacity(0.65))
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .foregroundStyle(.white.opacity(0.5))
            }
            .padding(14)
            .frame(minHeight: 58)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var cameraRollGridFooter: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("कैमरा रोल रिकॉर्डिंग")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Button("चुनें…") { showPhotoPicker = true }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(minHeight: 44)
            }
            if photoAuth == .authorized || photoAuth == .limited {
                if !cameraAssets.isEmpty {
                    LazyVStack(spacing: 8) {
                        ForEach(cameraAssets, id: \.localIdentifier) { asset in
                            CameraAssetRow(asset: asset) { openCameraAsset(asset) }
                        }
                    }
                }
            } else {
                cameraRollAccessCard
            }
        }
    }

    // MARK: - Actions & Sort Helpers

    private static func fileDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    private static func fileBytes(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    private func submitLinkFromBar() {
        downloadFocused = false
        let raw = downloadLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        guard let url = LinkRouter.normalize(raw) else {
            state.banner = "यह लिंक समझ नहीं आया। पूरा लिंक डालें (https://…)"
            return
        }
        downloadLink = ""
        showLinkSheet = false
        if let yt = LinkRouter.youtubeID(url) {
            state.presentYouTubeChoice(yt)
            return
        }
        state.path.append(.download(url))
    }

    private func startLinkDownload() {
        downloadFocused = false
        let raw = downloadLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        guard let url = LinkRouter.normalize(raw) else {
            state.banner = "यह लिंक समझ नहीं आया। पूरा लिंक डालें (https://…)"
            return
        }
        downloadLink = ""
        showLinkSheet = false
        if let yt = LinkRouter.youtubeID(url) {
            state.presentYouTubeDownload(yt)
            return
        }
        state.path.append(.download(url))
    }

    private func reload() {
        files = VideoLibrary.list()
    }

    private func deleteVideo(_ url: URL) {
        VideoLibrary.delete(url)
        state.libraryVersion += 1
        reload()
    }

    private func handlePickedDocuments(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        importing = true
        Task { @MainActor in
            var imported: [URL] = []
            var lastError: String?
            for u in urls {
                do {
                    let dest = try VideoLibrary.importFile(u, source: .files)
                    imported.append(dest)
                } catch {
                    lastError = error.localizedDescription
                }
            }
            importing = false
            state.libraryVersion += 1
            reload()
            if let err = lastError, imported.isEmpty {
                state.banner = "फाइल नहीं खुल पाई: \(err)"
            } else if imported.count == 1, let first = imported.first {
                state.path.append(.local(first))
            }
        }
    }

    private func requestPhotoAccess() {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            Task { @MainActor in
                photoAuth = status
                if status == .authorized || status == .limited {
                    loadCameraAssets()
                } else {
                    showPhotoPicker = true
                }
            }
        }
    }

    private func refreshCameraRollIfAuthorized() {
        let cur = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        photoAuth = cur
        if cur == .authorized || cur == .limited {
            loadCameraAssets()
        }
    }

    private func loadCameraAssets() {
        Task.detached(priority: .utility) {
            let opts = PHFetchOptions()
            opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            opts.fetchLimit = 30
            let result = PHAsset.fetchAssets(with: .video, options: opts)
            var list: [PHAsset] = []
            result.enumerateObjects { asset, _, _ in
                list.append(asset)
            }
            await MainActor.run {
                cameraAssets = list
            }
        }
    }

    private func openCameraAsset(_ asset: PHAsset) {
        importing = true
        let opts = PHVideoRequestOptions()
        opts.isNetworkAccessAllowed = true
        opts.deliveryMode = .highQualityFormat
        PHImageManager.default().requestAVAsset(forVideo: asset, options: opts) { avAsset, _, _ in
            if let urlAsset = avAsset as? AVURLAsset {
                let imported = try? VideoLibrary.importFile(urlAsset.url, source: .cameraRoll)
                Task { @MainActor in
                    importing = false
                    state.libraryVersion += 1
                    reload()
                    state.path.append(.local(imported ?? urlAsset.url))
                }
            } else {
                Task { @MainActor in
                    importing = false
                    state.banner = "कैमरा रोल वीडियो पढ़ने में दिक्कत आई — कृपया ऊपर + बटन से चुनें।"
                }
            }
        }
    }
}

// MARK: - List Row & Grid Card

private struct VideoListRow: View {
    let url: URL
    let progress: WatchProgressEntry?
    let showFolderTag: Bool
    let onTap: () -> Void
    let onShare: () -> Void
    let onDelete: () -> Void
    @State private var meta: VideoItemMeta?

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                ZStack(alignment: .bottomTrailing) {
                    VideoThumbnailView(url: url, meta: meta)
                        .frame(width: 116, height: 66)
                        .clipped()

                    if let dur = meta?.durationText {
                        Text(dur)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
                            .padding(5)
                    }

                    if let frac = resumeFraction {
                        VStack {
                            Spacer()
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(Color.white.opacity(0.24))
                                    Rectangle().fill(Theme.accent).frame(width: max(3, g.size.width * frac))
                                }
                            }
                            .frame(height: 3)
                        }
                    }
                }
                .frame(width: 116, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 5) {
                    Text(url.deletingPathExtension().lastPathComponent)
                        .font(.subheadline.weight(.semibold))
                        .lineSpacing(2)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    HStack(spacing: 6) {
                        FormatBadge(ext: url.pathExtension)
                        Text(meta?.sizeText ?? VideoMetadataCache.quickSizeText(url))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.65))
                        if showFolderTag {
                            let folder = VideoLibrary.sourceFolderName(for: url)
                            if folder != "अन्य वीडियो" {
                                Text("· \(folder.components(separatedBy: " ").first ?? folder)")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.5))
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Theme.accent)
            }
            .padding(10)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onTap) {
                Label("चलाएँ और डब करें", systemImage: "play.fill")
            }
            Button(action: onShare) {
                Label("शेयर करें", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive, action: onDelete) {
                Label("हटाएँ", systemImage: "trash")
            }
        }
        .task(id: url) {
            meta = await VideoMetadataCache.shared.load(for: url)
        }
    }

    private var resumeFraction: Double? {
        guard let p = progress, p.position >= 3 else { return nil }
        if p.duration > 0 { return p.progressFraction }
        if let d = meta?.durationSeconds, d > 0 { return min(1, max(0, p.position / d)) }
        return nil
    }
}

private struct VideoGridCard: View {
    let url: URL
    let progress: WatchProgressEntry?
    let onTap: () -> Void
    let onShare: () -> Void
    let onDelete: () -> Void
    @State private var meta: VideoItemMeta?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onTap) {
                ZStack(alignment: .bottomTrailing) {
                    VideoThumbnailView(url: url, meta: meta)
                        .frame(height: 104)
                        .frame(maxWidth: .infinity)
                        .clipped()

                    if let dur = meta?.durationText {
                        Text(dur)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 5))
                            .padding(6)
                    }

                    if let frac = resumeFraction {
                        VStack {
                            Spacer()
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(Color.white.opacity(0.24))
                                    Rectangle().fill(Theme.accent).frame(width: max(3, g.size.width * frac))
                                }
                            }
                            .frame(height: 3)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)

            Button(action: onTap) {
                Text(url.deletingPathExtension().lastPathComponent)
                    .font(.caption.weight(.semibold))
                    .lineSpacing(2)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
            }
            .buttonStyle(.plain)

            HStack(spacing: 6) {
                FormatBadge(ext: url.pathExtension)
                Text(meta?.sizeText ?? VideoMetadataCache.quickSizeText(url))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Menu {
                    Button(action: onTap) {
                        Label("चलाएँ और डब करें", systemImage: "play.fill")
                    }
                    Button(action: onShare) {
                        Label("शेयर करें", systemImage: "square.and.arrow.up")
                    }
                    Button(role: .destructive, action: onDelete) {
                        Label("हटाएँ", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
            }
        }
        .padding(10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.border, lineWidth: 1))
        .contextMenu {
            Button(action: onTap) {
                Label("चलाएँ और डब करें", systemImage: "play.fill")
            }
            Button(action: onShare) {
                Label("शेयर करें", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive, action: onDelete) {
                Label("हटाएँ", systemImage: "trash")
            }
        }
        .task(id: url) {
            meta = await VideoMetadataCache.shared.load(for: url)
        }
    }

    private var resumeFraction: Double? {
        guard let p = progress, p.position >= 3 else { return nil }
        if p.duration > 0 { return p.progressFraction }
        if let d = meta?.durationSeconds, d > 0 { return min(1, max(0, p.position / d)) }
        return nil
    }
}

struct FormatBadge: View {
    let ext: String
    var body: some View {
        let label = ext.isEmpty ? "VIDEO" : ext.uppercased()
        Text(label)
            .font(.system(size: 9.5, weight: .bold))
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(Theme.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(Theme.accent)
    }
}

// MARK: - Thumbnail View (Shared with HomeView Continue Watching)

struct VideoThumbnailView: View {
    let url: URL
    let meta: VideoItemMeta?

    var body: some View {
        ZStack {
            if let img = meta?.thumbnail {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                FilmStripPlaceholder(ext: url.pathExtension)
            }
        }
    }
}

private struct FilmStripPlaceholder: View {
    let ext: String

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Theme.elevated, Theme.deep],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack {
                sprocketBar
                Spacer()
                sprocketBar
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 6)

            VStack(spacing: 3) {
                Image(systemName: "film")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text(ext.isEmpty ? "VIDEO" : ext.uppercased())
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
    }

    private var sprocketBar: some View {
        HStack(spacing: 6) {
            ForEach(0..<7, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(.white.opacity(0.14))
                    .frame(width: 8, height: 3.5)
            }
        }
    }
}

// MARK: - Camera Roll Asset Row

private struct CameraAssetRow: View {
    let asset: PHAsset
    let onTap: () -> Void
    @State private var thumb: UIImage?
    @State private var imageRequestID: PHImageRequestID = PHInvalidImageRequestID

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                ZStack {
                    if let thumb {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                    } else {
                        FilmStripPlaceholder(ext: "MOV")
                    }
                }
                .frame(width: 100, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 9))

                VStack(alignment: .leading, spacing: 4) {
                    Text(assetTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        FormatBadge(ext: "CAMERA")
                        Text(LocalDubSession.clock(asset.duration))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.68))
                    }
                }
                Spacer()
                Image(systemName: "play.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Theme.accent)
            }
            .padding(10)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .task(id: asset.localIdentifier) {
            loadThumb()
        }
        .onDisappear {
            if imageRequestID != PHInvalidImageRequestID {
                PHImageManager.default().cancelImageRequest(imageRequestID)
                imageRequestID = PHInvalidImageRequestID
            }
        }
    }

    private var assetTitle: String {
        if let res = PHAssetResource.assetResources(for: asset).first {
            let n = (res.originalFilename as NSString).deletingPathExtension
            if !n.isEmpty { return n }
        }
        if let date = asset.creationDate {
            return DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .short)
        }
        return "रिकॉर्डिंग"
    }

    private func loadThumb() {
        if imageRequestID != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(imageRequestID)
            imageRequestID = PHInvalidImageRequestID
        }
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .opportunistic
        opts.isNetworkAccessAllowed = true
        imageRequestID = PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: 240, height: 140),
            contentMode: .aspectFill,
            options: opts
        ) { img, _ in
            if let img {
                Task { @MainActor in self.thumb = img }
            }
        }
    }
}

// MARK: - Thumbnail + Size + Duration Cache

struct VideoItemMeta: @unchecked Sendable {
    let sizeText: String
    let durationSeconds: Double?
    let durationText: String?
    let thumbnail: UIImage?
}

actor VideoMetadataCache {
    static let shared = VideoMetadataCache()
    private var cache: [String: VideoItemMeta] = [:]

    func invalidate(for url: URL) {
        let prefix = url.path + "#"
        for k in Array(cache.keys) where k.hasPrefix(prefix) {
            cache.removeValue(forKey: k)
        }
    }

    nonisolated static func quickSizeText(_ url: URL) -> String {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    func load(for url: URL) async -> VideoItemMeta {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        let key = "\(url.path)#\(bytes)"
        if let hit = cache[key] { return hit }

        let sizeStr = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        var durSeconds: Double?
        var thumbImage: UIImage?

        if MediaFormat.usesNativeAVPlayer(url) {
            let asset = AVURLAsset(url: url)
            if let d = try? await asset.load(.duration).seconds, d.isFinite, d > 0 {
                durSeconds = d
            }
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 360, height: 220)
            let sampleSec = min(1.5, max(0, (durSeconds ?? 2.0) * 0.1))
            let t = CMTime(seconds: sampleSec, preferredTimescale: 600)
            if let (cg, _) = try? await gen.image(at: t) {
                thumbImage = UIImage(cgImage: cg)
            } else if let (cg0, _) = try? await gen.image(at: .zero) {
                thumbImage = UIImage(cgImage: cg0)
            }
        } else {
            durSeconds = SubtitleExtractor.mkvDuration(url: url)
        }

        let durText = durSeconds.flatMap { $0 > 0 ? LocalDubSession.clock($0) : nil }
        let meta = VideoItemMeta(sizeText: sizeStr, durationSeconds: durSeconds, durationText: durText, thumbnail: thumbImage)
        if cache.count > 120 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = meta
        return meta
    }
}

// MARK: - UIDocumentPickerViewController Wrapper ("Browse Files")

struct DocumentVideoPicker: UIViewControllerRepresentable {
    var onPick: ([URL]) -> Void

    static var supportedContentTypes: [UTType] {
        var types: [UTType] = [.movie, .video, .audiovisualContent, .audio, .mpeg2TransportStream]
        let customIDs = [
            "org.matroska.mkv",
            "org.webmproject.webm",
            "com.microsoft.windows-media-wmv",
            "com.adobe.flash.video",
            "org.videolan.ogg-video"
        ]
        for id in customIDs {
            if let t = UTType(id), !types.contains(t) { types.append(t) }
        }
        for ext in MediaFormat.allPlayableExtensions {
            if let t = UTType(filenameExtension: ext), !types.contains(t) { types.append(t) }
        }
        return types
    }

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: Self.supportedContentTypes, asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onPick([])
        }
    }
}

// MARK: - PHPickerViewController Wrapper ("Camera Roll")

struct CameraRollVideoPicker: UIViewControllerRepresentable {
    var onComplete: ([URL], String?) -> Void
    var onStartImport: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onComplete: onComplete, onStartImport: onStartImport)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .videos
        config.preferredAssetRepresentationMode = .current
        config.selectionLimit = 0
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onComplete: ([URL], String?) -> Void
        let onStartImport: () -> Void

        init(onComplete: @escaping ([URL], String?) -> Void, onStartImport: @escaping () -> Void) {
            self.onComplete = onComplete
            self.onStartImport = onStartImport
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard !results.isEmpty else { return }
            Task { @MainActor in self.onStartImport() }

            let group = DispatchGroup()
            let lock = NSLock()
            var imported: [URL] = []
            var firstError: String?

            for r in results {
                let provider = r.itemProvider
                let typeID = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
                    ? UTType.movie.identifier
                    : (provider.registeredTypeIdentifiers.first ?? UTType.movie.identifier)
                group.enter()
                provider.loadFileRepresentation(forTypeIdentifier: typeID) { tempURL, err in
                    defer { group.leave() }
                    if let tempURL {
                        do {
                            let dest = try VideoLibrary.importFile(tempURL, source: .cameraRoll)
                            lock.lock()
                            imported.append(dest)
                            lock.unlock()
                        } catch {
                            lock.lock()
                            if firstError == nil { firstError = error.localizedDescription }
                            lock.unlock()
                        }
                    } else if let err {
                        lock.lock()
                        if firstError == nil { firstError = err.localizedDescription }
                        lock.unlock()
                    }
                }
            }

            group.notify(queue: .main) {
                self.onComplete(imported, imported.isEmpty ? firstError : nil)
            }
        }
    }
}
