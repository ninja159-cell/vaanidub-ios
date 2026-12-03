import AVFoundation
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    var isSheet: Bool = false

    @State private var previewSynth = AVSpeechSynthesizer()
    @State private var previewPCM = PCMPlayer()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !isSheet {
                HStack {
                    Text("सेटिंग")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.white)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 6)
                .background(Theme.deep)
            }

            Form {
                Section {
                    Picker("भाषा", selection: $state.target) {
                        ForEach(DubLanguage.allCases) { Text("\($0.name) — \($0.hindiName)").tag($0) }
                    }
                    .listRowBackground(Theme.card)

                    Picker("आवाज़ का तरीका", selection: $state.voiceMode) {
                        ForEach(VoiceMode.allCases) { Text($0.title).tag($0) }
                    }
                    .listRowBackground(Theme.card)

                    if state.target == .hi {
                        Toggle("आम बोलचाल वाली हिंदी (Hinglish)", isOn: $state.hinglish)
                            .listRowBackground(Theme.card)
                    }

                    Picker("कैप्शन मोड", selection: $state.captionMode) {
                        ForEach(CaptionDisplayMode.allCases) { Text($0.title).tag($0) }
                    }
                    .listRowBackground(Theme.card)

                    Picker("OCR भाषा", selection: $state.ocrLanguage) {
                        ForEach(OCRLanguageOption.allCases) { Text($0.title).tag($0) }
                    }
                    .listRowBackground(Theme.card)

                    HStack {
                        Text("डब समय अंतर")
                        Slider(value: $state.dubOffset, in: -1.0...1.0, step: 0.1)
                            .tint(Theme.accent)
                        Text(String(format: "%+.1fs", state.dubOffset))
                            .monospacedDigit()
                            .frame(width: 48, alignment: .trailing)
                    }
                    .listRowBackground(Theme.card)

                    Toggle("डब पीछे रहे तो वीडियो थोड़ा धीमा करें", isOn: $state.autoSlow)
                        .listRowBackground(Theme.card)

                    Toggle("डब लैग दिखाओ", isOn: $state.showDubLag)
                        .listRowBackground(Theme.card)
                } header: {
                    Text("डब")
                } footer: {
                    Text("“डब लैग दिखाओ” चालू करने पर प्लेयर पर औसत डब लैग (लाइन का समय बनाम असली ऑडियो शुरू होने का समय) और प्री-सिंथेसिस बफ़र दिखता है।")
                        .lineSpacing(2)
                }

                Section {
                    let voices = VoiceCatalog.voices(for: state.target)
                    let packs = VoiceLibrary.hasVoices(for: state.target) ? VoiceLibrary.allUsablePacks : []
                    Picker("आवाज़", selection: Binding(
                        get: { state.voiceIDs[state.target.rawValue] ?? "" },
                        set: { state.voiceIDs[state.target.rawValue] = $0 })) {
                        Text(defaultLabel).tag("")
                        ForEach(packs, id: \.name) { p in
                            ForEach(p.speakers) { sp in Text(sp.name).tag(sp.id) }
                        }
                        ForEach(voices, id: \.identifier) { v in
                            Text("iPhone · \(v.name) · \(VoiceCatalog.qualityName(v)) \(VoiceCatalog.genderName(v))").tag(v.identifier)
                        }
                    }
                    .listRowBackground(Theme.card)

                    Button {
                        preview()
                    } label: {
                        Label("आवाज़ सुनें", systemImage: "speaker.wave.2.fill")
                            .frame(minHeight: 36)
                    }
                    .listRowBackground(Theme.card)

                    if VoiceLibrary.packs.contains(where: { $0.crashedBefore }) {
                        Button("बंद हुई आवाज़ें फिर से आज़माएँ") {
                            VoiceLibrary.packs.forEach { $0.resetCrashFlag() }
                        }
                        .listRowBackground(Theme.card)
                    }
                } header: {
                    Text("\(state.target.hindiName) की आवाज़ (कहानीकार)")
                } footer: {
                    if state.target == .hi {
                        Text(VoiceLibrary.hasHindiVoices
                             ? "रोहन, प्रथम और कोकोरो न्यूरल आवाज़ें 40 सेकंड आगे से प्री-सिंथेसाइज़ होती हैं ताकि हर लाइन समय पर बोले।"
                             : "फोन वाली आवाज़ें इस ऐप में नहीं लगीं — iPhone की आवाज़ इस्तेमाल हो रही है।")
                            .lineSpacing(2)
                    } else if state.target == .en && VoiceLibrary.hasVoices(for: .en) {
                        Text("अंग्रेज़ी की ऑफ़लाइन आवाज़ें (हार्ट, माइकल, एम्मा, जो, एल्बा) — वही जो वाणीडब के Windows ऐप में हैं।")
                            .lineSpacing(2)
                    } else {
                        Text("और अच्छी आवाज़ें: iPhone Settings → Accessibility → Spoken Content → Voices → \(state.target.hindiName) → “Enhanced/Premium” आवाज़ डाउनलोड करें।")
                            .lineSpacing(2)
                    }
                }

                Section {
                    HStack {
                        Text("मूल आवाज़")
                        Slider(value: $state.origVolume, in: 0...1)
                            .tint(Theme.accent)
                        Text("\(Int(state.origVolume * 100))%")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                    .listRowBackground(Theme.card)

                    Toggle("YouTube / वेब: डब बोलते समय मूल आवाज़ बंद", isOn: $state.ytMuteWhileSpeaking)
                        .listRowBackground(Theme.card)
                } header: {
                    Text("मूल आवाज़ (डब बोलते समय)")
                } footer: {
                    Text("फाइल वाले वीडियो में डब बोलते समय मूल आवाज़ अपने-आप धीमी हो जाती है।")
                        .lineSpacing(2)
                }

                Section {
                    Picker("मॉडल", selection: $state.model) {
                        ForEach(WhisperModel.allCases) { Text($0.title).tag($0) }
                    }
                    .listRowBackground(Theme.card)
                } header: {
                    Text("बोली पहचानना (फाइल वाले वीडियो)")
                } footer: {
                    Text("पहली बार मॉडल इंटरनेट से डाउनलोड होता है, फिर बिना इंटरनेट चलता है। अनुवाद Apple का on-device Translation करता है।")
                        .lineSpacing(2)
                }

                Section("बारे में") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.7.2")
                        .listRowBackground(Theme.card)
                    Text("टेक्स्ट सबटाइटल वाले वीडियो तुरंत सबटाइटल से डब होते हैं। स्क्रीन पर लिखे (hardsub / PGS / VobSub) सबटाइटल फोन पर ही Apple Vision OCR से पढ़े जाते हैं। बाकी वीडियो Whisper से सुनकर, Apple Translation से अनुवाद करके, ऑन-डिवाइस न्यूरल या iPhone आवाज़ों में बोले जाते हैं।")
                        .font(.footnote)
                        .lineSpacing(3)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Theme.card)
                }
            }
            .scrollContentBackground(.hidden)
        }
        .background(Theme.deep.ignoresSafeArea())
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
        .onDisappear {
            previewSynth.stopSpeaking(at: .immediate)
            previewPCM.shutdown()
        }
        .toolbar {
            if isSheet {
                ToolbarItem(placement: .confirmationAction) {
                    Button("हो गया") { dismiss() }
                }
            }
        }
    }

    private var defaultLabel: String {
        if let v = VoiceLibrary.defaultVoice(for: state.target) {
            let speakerName = v.0.speakers.first(where: { $0.sid == v.1 })?.name
                ?? v.0.speakers.first?.name
                ?? v.0.name
            return "अपने आप (\(speakerName))"
        }
        return "अपने आप (सबसे अच्छी)"
    }

    private func preview() {
        let samples: [DubLanguage: String] = [
            .hi: "नमस्ते दोस्तों, आज हम एक नई कहानी शुरू करते हैं।",
            .en: "Hello friends, today we begin a new story.",
            .ja: "みなさん、こんにちは。今日は新しい物語を始めます。",
            .zh: "朋友们好，今天我们开始一个新的故事。",
        ]
        let text = samples[state.target] ?? ""
        let id = state.voiceIDs[state.target.rawValue] ?? ""
        previewSynth.stopSpeaking(at: .immediate)
        previewPCM.stop()
        let packVoice: (VoicePack, Int)? = VoiceLibrary.hasVoices(for: state.target)
            ? (VoiceLibrary.resolve(id) ?? (id.isEmpty ? VoiceLibrary.defaultVoice(for: state.target) : nil)) : nil
        if let pv = packVoice {
            Task { @MainActor in
                if let a = await pv.0.synthesize(text, sid: pv.1, speed: 1, lang: state.target.rawValue) {
                    previewPCM.play(a.samples, sampleRate: a.sampleRate) {}
                }
            }
            return
        }
        let u = AVSpeechUtterance(string: text)
        u.voice = id.isEmpty ? VoiceCatalog.voices(for: state.target).first : AVSpeechSynthesisVoice(identifier: id)
        previewSynth.speak(u)
    }
}
