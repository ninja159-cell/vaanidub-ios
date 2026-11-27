import AVFoundation
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var previewSynth = AVSpeechSynthesizer()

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
                    Picker("आवाज़", selection: Binding(
                        get: { state.voiceIDs[state.target.rawValue] ?? "" },
                        set: { state.voiceIDs[state.target.rawValue] = $0 })) {
                        Text("अपने आप (सबसे अच्छी)").tag("")
                        ForEach(voices, id: \.identifier) { v in
                            Text("\(v.name) · \(VoiceCatalog.qualityName(v)) \(VoiceCatalog.genderName(v))").tag(v.identifier)
                        }
                    }
                    Button("आवाज़ सुनें") { preview() }
                } header: {
                    Text("\(state.target.hindiName) की आवाज़")
                } footer: {
                    Text("और अच्छी आवाज़ें: iPhone Settings → Accessibility → Spoken Content → Voices → \(state.target.hindiName) → “Enhanced/Premium” आवाज़ डाउनलोड करें।")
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

    private func preview() {
        let samples: [DubLanguage: String] = [
            .hi: "नमस्ते दोस्तों, आज हम एक नई कहानी शुरू करते हैं।",
            .en: "Hello friends, today we begin a new story.",
            .ja: "みなさん、こんにちは。今日は新しい物語を始めます。",
            .zh: "朋友们好，今天我们开始一个新的故事。",
        ]
        let u = AVSpeechUtterance(string: samples[state.target] ?? "")
        let id = state.voiceIDs[state.target.rawValue] ?? ""
        u.voice = id.isEmpty ? VoiceCatalog.voices(for: state.target).first : AVSpeechSynthesisVoice(identifier: id)
        previewSynth.stopSpeaking(at: .immediate)
        previewSynth.speak(u)
    }
}
