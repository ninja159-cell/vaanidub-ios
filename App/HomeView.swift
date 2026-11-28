import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        NavigationStack(path: $state.path) {
            HomeView()
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .local(let url): LocalPlayerView(url: url)
                    case .youtube(let id): YouTubeDubView(videoId: id)
                    case .web(let url): WebBrowserView(url: url)
                    case .download(let url): DownloadView(url: url)
                    }
                }
        }
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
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
    @State private var showSettings = false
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
        .navigationTitle("")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView().environmentObject(state) }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.movie, .video, .audiovisualContent, .audio], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let u = urls.first { state.open(url: u) }
            recent = VideoLibrary.list()
        }
        .onAppear { recent = VideoLibrary.list() }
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
            Button(action: go) {
                Text("चलाओ और डब करो").frame(maxWidth: .infinity).padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private var fileBox: some View {
        Button { picking = true } label: {
            HStack {
                Image(systemName: "folder.fill").font(.title2)
                VStack(alignment: .leading) {
                    Text("फाइल से चलाएँ").font(.headline)
                    Text("Files, Telegram से सेव किए या डाउनलोड किए वीडियो").font(.caption).opacity(0.75)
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
            Text("आपके वीडियो").font(.headline).foregroundStyle(.white)
            ForEach(recent.prefix(12), id: \.self) { u in
                Button { state.path.append(.local(u)) } label: {
                    HStack {
                        Image(systemName: "play.rectangle.fill").foregroundStyle(Theme.accent)
                        Text(u.deletingPathExtension().lastPathComponent).lineLimit(1).foregroundStyle(.white)
                        Spacer()
                    }
                    .padding(.vertical, 6)
                }
                .contextMenu {
                    Button(role: .destructive) {
                        try? FileManager.default.removeItem(at: u)
                        recent = VideoLibrary.list()
                    } label: { Label("हटाएँ", systemImage: "trash") }
                }
            }
        }
    }

    private var shareHelp: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Telegram या किसी और ऐप से").font(.headline).foregroundStyle(.white)
            Text("वीडियो खोलें → Share (⤴︎) → ऐप की लिस्ट में VaaniDub चुनें। VaaniDub न दिखे तो “Save to Files” करें और यहाँ “फाइल से चलाएँ” दबाएँ।")
                .font(.footnote).foregroundStyle(.white.opacity(0.7))
        }
        .padding(14)
        .background(Theme.card.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
    }

    private func go() {
        linkFocused = false
        state.open(link: link)
    }
}
