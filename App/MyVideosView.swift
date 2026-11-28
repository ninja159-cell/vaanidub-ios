import AVFoundation
import Photos
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct MyVideosView: View {
    @EnvironmentObject var state: AppState
    @AppStorage("videosGridMode") private var gridMode = false
    @State private var files: [URL] = []
    @State private var searchText = ""
    @State private var downloadLink = ""
    @FocusState private var downloadFocused: Bool
    @State private var showDocumentPicker = false
    @State private var showPhotoPicker = false
    @State private var importing = false

    // Optional live camera-roll recordings section when Photo Library access is granted
    @State private var photoAuth: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var cameraAssets: [PHAsset] = []

    private var filteredFiles: [URL] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return files }
        return files.filter { $0.lastPathComponent.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerBar
                importBar
                linkDownloadBox
                if files.count > 2 || !searchText.isEmpty {
                    searchBar
                }

                if importing {
                    HStack(spacing: 10) {
                        ProgressView().tint(Theme.accent)
                        Text("वीडियो जोड़ा जा रहा है…")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                }

                documentsSection

                cameraRollSection
            }
            .padding(20)
        }
        .background(Theme.deep.ignoresSafeArea())
        .refreshable { reload() }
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
        .onAppear {
            reload()
            refreshCameraRollIfAuthorized()
        }
        .onChange(of: state.libraryVersion) { _, _ in
            reload()
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("My Videos")
                    .font(.system(size: 30, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                Text("सभी फॉर्मैट (MKV, MP4, AVI, TS, FLV, WMV…) चलाएँ और डब करें")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
            }
            Spacer()
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { gridMode.toggle() }
            } label: {
                Image(systemName: gridMode ? "list.bullet" : "square.grid.2x2")
                    .font(.headline)
                    .foregroundStyle(Theme.accent)
                    .padding(9)
                    .background(Theme.card, in: Circle())
            }
            .accessibilityLabel(gridMode ? "List view" : "Grid view")
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.white.opacity(0.6))
            TextField("वीडियो खोजें (MKV, MP4, AVI…)", text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(.white)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
        }
        .padding(10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private var linkDownloadBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("लिंक से वीडियो डाउनलोड करें", systemImage: "arrow.down.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            HStack(spacing: 8) {
                TextField("सीधा वीडियो लिंक (MP4, MKV, M3U8 या पेज URL)", text: $downloadLink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .focused($downloadFocused)
                    .onSubmit(startLinkDownload)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                Button {
                    if let s = UIPasteboard.general.string { downloadLink = s }
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .foregroundStyle(Theme.accent)
                }
                Button(action: startLinkDownload) {
                    Text("Download")
                        .font(.subheadline.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            downloadLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? Color.white.opacity(0.14) : Theme.accent,
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                        .foregroundStyle(
                            downloadLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? Color.white.opacity(0.5) : Color(red: 0.01, green: 0.14, blue: 0.13)
                        )
                }
                .buttonStyle(.plain)
                .disabled(downloadLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(10)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        }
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
        if let yt = LinkRouter.youtubeID(url) {
            state.path.append(.youtube(yt))
            return
        }
        state.path.append(.download(url))
    }

    // MARK: - Top Import Action Buttons (Browse Files + Camera Roll PHPicker)

    private var importBar: some View {
        HStack(spacing: 12) {
            Button {
                showDocumentPicker = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "folder.badge.plus")
                        .font(.title3)
                        .foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Browse Files")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                        Text("MKV, MP4, AVI, TS…")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            }

            Button {
                showPhotoPicker = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.title3)
                        .foregroundStyle(Theme.gold)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Camera Roll")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                        Text("रिकॉर्डिंग चुनें")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    // MARK: - App Documents Videos Section

    @ViewBuilder
    private var documentsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("ऐप के वीडियो (\(filteredFiles.count))")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                if !files.isEmpty {
                    Text(DubLanguage.allCases.first { $0 == state.target }?.hindiName ?? "")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Theme.accent.opacity(0.2), in: Capsule())
                        .foregroundStyle(Theme.accent)
                }
            }

            if filteredFiles.isEmpty {
                emptyDocumentsCard
            } else if gridMode {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 14) {
                    ForEach(filteredFiles, id: \.self) { url in
                        VideoGridCard(url: url, onTap: {
                            state.path.append(.local(url))
                        }, onDelete: {
                            deleteVideo(url)
                        })
                    }
                }
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(filteredFiles, id: \.self) { url in
                        VideoListRow(url: url, onTap: {
                            state.path.append(.local(url))
                        }, onDelete: {
                            deleteVideo(url)
                        })
                    }
                }
            }
        }
    }

    private var emptyDocumentsCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "film.stack")
                .font(.system(size: 38))
                .foregroundStyle(Theme.accent.opacity(0.85))
            Text(searchText.isEmpty ? "अभी कोई वीडियो सेव नहीं है" : "कोई मिलता-जुलता वीडियो नहीं मिला")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            Text("ऊपर “Browse Files” या “Camera Roll” से कोई भी वीडियो (MKV, AVI, MP4, MOV, TS, FLV, WMV…) चुनें, या Telegram / Files से “Open in / Copy to VaaniDub” करें।")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .background(Theme.card.opacity(0.65), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Camera Roll Recordings Section

    @ViewBuilder
    private var cameraRollSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("कैमरा रोल रिकॉर्डिंग")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Button("चुनें…") { showPhotoPicker = true }
                    .font(.subheadline)
                    .foregroundStyle(Theme.accent)
            }

            if photoAuth == .authorized || photoAuth == .limited {
                if cameraAssets.isEmpty {
                    Text("कैमरा रोल में कोई वीडियो नहीं मिला — “चुनें…” दबाकर वीडियो खोलें।")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.65))
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.card.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(cameraAssets, id: \.localIdentifier) { asset in
                            CameraAssetRow(asset: asset) {
                                openCameraAsset(asset)
                            }
                        }
                    }
                }
            } else {
                Button {
                    requestPhotoAccess()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "video.badge.checkmark")
                            .font(.title3)
                            .foregroundStyle(Theme.gold)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("कैमरा रोल के वीडियो यहाँ दिखाएँ")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text("अनुमति दें या ऊपर “Camera Roll” बटन से बिना पूरी अनुमति के एक वीडियो चुनें")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.7))
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .padding(14)
                    .background(Theme.card.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
    }

    // MARK: - Actions

    private func reload() {
        files = VideoLibrary.list()
    }

    private func deleteVideo(_ url: URL) {
        VideoLibrary.delete(url)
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
                    let dest = try VideoLibrary.importFile(u)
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
                let imported = try? VideoLibrary.importFile(urlAsset.url)
                Task { @MainActor in
                    importing = false
                    state.libraryVersion += 1
                    reload()
                    state.path.append(.local(imported ?? urlAsset.url))
                }
            } else {
                Task { @MainActor in
                    importing = false
                    state.banner = "कैमरा रोल वीडियो पढ़ने में दिक्कत आई — कृपया ऊपर “Camera Roll” बटन से चुनें।"
                }
            }
        }
    }
}

// MARK: - List Row & Grid Card

private struct VideoListRow: View {
    let url: URL
    let onTap: () -> Void
    let onDelete: () -> Void
    @State private var meta: VideoItemMeta?

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                VideoThumbnailView(url: url, meta: meta)
                    .frame(width: 112, height: 66)
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 5) {
                    Text(url.deletingPathExtension().lastPathComponent)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    HStack(spacing: 6) {
                        FormatBadge(ext: url.pathExtension)
                        Text(meta?.sizeText ?? VideoMetadataCache.quickSizeText(url))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.68))
                        if let dur = meta?.durationText {
                            Text("· \(dur)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.68))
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
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onTap) {
                Label("चलाएँ और डब करें", systemImage: "play.fill")
            }
            ShareLink(item: url) {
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
}

private struct VideoGridCard: View {
    let url: URL
    let onTap: () -> Void
    let onDelete: () -> Void
    @State private var meta: VideoItemMeta?

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottomTrailing) {
                    VideoThumbnailView(url: url, meta: meta)
                        .frame(height: 104)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 10))

                    if let dur = meta?.durationText {
                        Text(dur)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 5))
                            .padding(6)
                    }
                }

                Text(url.deletingPathExtension().lastPathComponent)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    FormatBadge(ext: url.pathExtension)
                    Text(meta?.sizeText ?? VideoMetadataCache.quickSizeText(url))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.65))
                    Spacer(minLength: 0)
                }
            }
            .padding(10)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onTap) {
                Label("चलाएँ और डब करें", systemImage: "play.fill")
            }
            ShareLink(item: url) {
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
}

private struct FormatBadge: View {
    let ext: String
    var body: some View {
        let label = ext.isEmpty ? "VIDEO" : ext.uppercased()
        let isVLC = !MediaFormat.nativeExtensions.contains(ext.lowercased())
        Text(label)
            .font(.system(size: 9, weight: .heavy, design: .rounded))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background((isVLC ? Theme.gold : Theme.accent).opacity(0.22), in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(isVLC ? Theme.gold : Theme.accent)
    }
}

// MARK: - Thumbnail View (Native AVAssetImageGenerator + Film-Strip Placeholder for VLC formats)

private struct VideoThumbnailView: View {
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
                colors: [Color(red: 0.05, green: 0.18, blue: 0.20), Color(red: 0.02, green: 0.09, blue: 0.11)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            // Film-strip sprocket holes top & bottom
            VStack {
                sprocketBar
                Spacer()
                sprocketBar
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)

            VStack(spacing: 3) {
                Image(systemName: "film")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text(ext.isEmpty ? "VIDEO" : ext.uppercased())
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
    }

    private var sprocketBar: some View {
        HStack(spacing: 6) {
            ForEach(0..<7, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(.white.opacity(0.18))
                    .frame(width: 8, height: 4)
            }
        }
    }
}

// MARK: - Camera Roll Asset Row

private struct CameraAssetRow: View {
    let asset: PHAsset
    let onTap: () -> Void
    @State private var thumb: UIImage?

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
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                Spacer()
                Image(systemName: "play.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Theme.gold)
            }
            .padding(10)
            .background(Theme.card.opacity(0.8), in: RoundedRectangle(cornerRadius: 13))
        }
        .buttonStyle(.plain)
        .task(id: asset.localIdentifier) {
            loadThumb()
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
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .opportunistic
        opts.isNetworkAccessAllowed = true
        PHImageManager.default().requestImage(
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
    let durationText: String?
    let thumbnail: UIImage?
}

actor VideoMetadataCache {
    static let shared = VideoMetadataCache()
    private var cache: [String: VideoItemMeta] = [:]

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
        let meta = VideoItemMeta(sizeText: sizeStr, durationText: durText, thumbnail: thumbImage)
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
                            // Must copy synchronously before this closure returns (iOS deletes tempURL right after)
                            let dest = try VideoLibrary.importFile(tempURL)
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
