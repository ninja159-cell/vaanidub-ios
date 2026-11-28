import AVFoundation
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var previewSynth = AVSpeechSynthesizer()
    @State private var previewPCM = PCMPlayer()

    var body: some View {
        NavigationStack {
            Form {
                Section("डब") {
                    Picker("भाषा", selection: $state.target) {
                        ForEach(DubLanguage.allCases) { Text("\($0.name) — \($0.hindiName)").tag($0) }
                    }
                    Picker("आवाज़ का तरीका", selection: $state.voiceMode) {
                        ForEach(VoiceMode.allCases) { Text($0.title).tag($0) }
                    }
                    if state.target == .hi {
                        Toggle("आम बोलचाल वाली हिंदी (Hinglish)", isOn: $state.hinglish)
                    }
                    Toggle("डब पीछे रहे तो वीडियो थोड़ा धीमा करें", isOn: $state.autoSlow)
                }

                Section {
                    let voices = VoiceCatalog.voices(for: state.target)
                    let packs = state.target == .hi ? VoiceLibrary.usablePacks : []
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
                    Button("आवाज़ सुनें") { preview() }
                    if state.target == .hi && VoiceLibrary.packs.contains(where: { $0.crashedBefore }) {
                        Button("बंद हुई आवाज़ें फिर से आज़माएँ") { VoiceLibrary.packs.forEach { $0.resetCrashFlag() } }
                    }
                } header: {
                    Text("\(state.target.hindiName) की आवाज़ (कहानीकार)")
                } footer: {
                    if state.target == .hi {
                        Text(VoiceLibrary.hasHindiVoices
                             ? "रोहन और प्रथम असली आदमियों की रिकॉर्डिंग से बनी आवाज़ें हैं। “किरदार के हिसाब से” में आदमी/औरत/लड़की की आवाज़ अपने आप चुनी जाती है।"
                             : "फोन वाली आवाज़ें इस ऐप में नहीं लगीं — iPhone की आवाज़ इस्तेमाल हो रही है।")
                    } else {
                        Text("और अच्छी आवाज़ें: iPhone Settings → Accessibility → Spoken Content → Voices → \(state.target.hindiName) → “Enhanced/Premium” आवाज़ डाउनलोड करें। पुरुष/महिला आवाज़ यहीं चुनें।")
                    }
                }

                Section {
                    HStack {
                        Text("मूल आवाज़")
                        Slider(value: $state.origVolume, in: 0...1)
                        Text("\(Int(state.origVolume * 100))%").monospacedDigit().frame(width: 44)
                    }
                    Toggle("YouTube: डब बोलते समय मूल आवाज़ बंद", isOn: $state.ytMuteWhileSpeaking)
                } header: {
                    Text("मूल आवाज़ (डब बोलते समय)")
                } footer: {
                    Text("फाइल वाले वीडियो में मूल आवाज़ धीमी होती है; YouTube में iPhone सिर्फ़ बंद/चालू करने देता है।")
                }

                Section {
                    Picker("मॉडल", selection: $state.model) {
                        ForEach(WhisperModel.allCases) { Text($0.title).tag($0) }
                    }
                } header: {
                    Text("बोली पहचानना (फाइल वाले वीडियो)")
                } footer: {
                    Text("पहली बार मॉडल इंटरनेट से डाउनलोड होता है, फिर बिना इंटरनेट चलता है। अनुवाद Apple का on-device Translation करता है — पहली बार भाषा डाउनलोड करने को पूछेगा।")
                }

                Section("बारे में") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
                    Text("YouTube वीडियो YouTube के सबटाइटल और उसके अनुवाद से डब होते हैं। बाकी वीडियो फोन पर Whisper से सुनकर, Apple Translation से अनुवाद करके, iPhone की आवाज़ों में बोले जाते हैं।")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("सेटिंग्स")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("हो गया") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }

    private var defaultLabel: String {
        if state.target == .hi, let v = VoiceLibrary.defaultNarrator {
            return "अपने आप (\(v.0.speakers[min(v.1, v.0.speakers.count - 1)].name))"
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
        let packVoice: (VoicePack, Int)? = state.target == .hi
            ? (VoiceLibrary.resolve(id) ?? (id.isEmpty ? VoiceLibrary.defaultNarrator : nil)) : nil
        if let pv = packVoice {
            Task { @MainActor in
                if let a = await pv.0.synthesize(text, sid: pv.1, speed: 1) {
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
