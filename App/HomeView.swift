import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject var state: AppState
    @State private var showSettings = false

    var body: some View {
        NavigationStack(path: $state.path) {
            TabView(selection: $state.selectedTab) {
                HomeView()
                    .tabItem { Label("होम", systemImage: "house.fill") }
                    .tag(AppTab.home)

                MyVideosView()
                    .tabItem { Label("My Videos", systemImage: "film.stack.fill") }
                    .tag(AppTab.videos)
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .local(let url): UniversalPlayerView(url: url)
                case .youtube(let id): YouTubeDubView(videoId: id)
                case .web(let url): WebBrowserView(url: url)
                case .download(let url): DownloadView(url: url)
                }
            }
        }
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showSettings) { SettingsView().environmentObject(state) }
        .task {
            // get the speech model ready in the background, so dubbing starts fast
            // (the Vaani voices load when the first Hindi dub starts, not at launch)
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
    @State private var link = ""
    @State private var picking = false
    @State private var recent: [URL] = []
    @FocusState private var linkFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                languagePicker
                linkBox
                fileBox
                if !recent.isEmpty { recentList }
                shareHelp
            }
            .padding(20)
        }
        .background(Theme.deep.ignoresSafeArea())
        .sheet(isPresented: $picking) {
            DocumentVideoPicker { urls in
                if let first = urls.first {
                    state.open(url: first)
                }
                recent = VideoLibrary.list()
            }
        }
        .onAppear { recent = VideoLibrary.list() }
        .onChange(of: state.libraryVersion) { _, _ in
            recent = VideoLibrary.list()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "waveform.circle.fill").font(.system(size: 34)).foregroundStyle(Theme.accent)
                Text("VaaniDub").font(.system(size: 34, weight: .heavy, design: .rounded)).foregroundStyle(.white)
            }
            Text("किसी भी भाषा का वीडियो, अपनी भाषा में सुनें। सब कुछ फोन पर ही होता है।")
                .font(.subheadline).foregroundStyle(.white.opacity(0.75))
        }
    }

    private var languagePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("किस भाषा में सुनना है?").font(.headline).foregroundStyle(.white)
            Picker("भाषा", selection: $state.target) {
                ForEach(DubLanguage.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }

    private var linkBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("लिंक से चलाएँ", systemImage: "link").font(.headline).foregroundStyle(.white)
            HStack {
                TextField("YouTube या किसी भी वीडियो का लिंक", text: $link)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.URL).submitLabel(.go)
                    .focused($linkFocused)
                    .onSubmit(go)
                Button {
                    if let s = UIPasteboard.general.string { link = s }
                } label: { Image(systemName: "doc.on.clipboard") }
            }
            .padding(12)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 10) {
                Button(action: go) {
                    Text("चलाओ और डब करो").frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)

                Button(action: downloadDirect) {
                    Label("डाउनलोड", systemImage: "arrow.down.circle")
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .tint(Theme.accent)
                .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private var fileBox: some View {
        Button { picking = true } label: {
            HStack {
                Image(systemName: "folder.fill").font(.title2)
                VStack(alignment: .leading) {
                    Text("फाइल से चलाएँ").font(.headline)
                    Text("MKV, MP4, AVI, MOV, TS — Files या Telegram से सेव किए वीडियो").font(.caption).opacity(0.75)
                }
                Spacer()
                Image(systemName: "chevron.right")
            }
            .foregroundStyle(.white)
            .padding(14)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var recentList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("आपके वीडियो").font(.headline).foregroundStyle(.white)
                Spacer()
                Button("My Videos →") { state.selectedTab = .videos }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
            }
            ForEach(recent.prefix(8), id: \.self) { u in
                Button { state.path.append(.local(u)) } label: {
                    HStack {
                        Image(systemName: "play.rectangle.fill").foregroundStyle(Theme.accent)
                        Text(u.deletingPathExtension().lastPathComponent).lineLimit(1).foregroundStyle(.white)
                        Spacer()
                        Text(u.pathExtension.uppercased())
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .padding(.vertical, 6)
                }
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

    private var shareHelp: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Telegram या Files से सीधा खोलें (MKV / MP4 / AVI)").font(.headline).foregroundStyle(.white)
            Text("वीडियो खोलें → Share (⤴︎) → “Copy to VaaniDub” / “Open in VaaniDub” चुनें। वीडियो अपने-आप खुलेगा और “My Videos” में सेव रहेगा।")
                .font(.footnote).foregroundStyle(.white.opacity(0.7))
        }
        .padding(14)
        .background(Theme.card.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
    }

    private func go() {
        linkFocused = false
        state.open(link: link)
    }

    private func downloadDirect() {
        linkFocused = false
        guard let url = LinkRouter.normalize(link) else {
            state.banner = "यह लिंक समझ नहीं आया। पूरा लिंक डालें (https://…)"
            return
        }
        if let yt = LinkRouter.youtubeID(url) {
            state.path.append(.youtube(yt))
            return
        }
        state.path.append(.download(url))
    }
}
