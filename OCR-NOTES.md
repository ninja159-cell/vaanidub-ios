# VaaniDub iOS 0.7.0 — On-Screen OCR, Source Priority & Testing Guide

## Architecture Overview

VaaniDub iOS 0.7.0 brings the Windows desktop 1.16 on-screen subtitle OCR pipeline (`docs/desktop-reference/ocr-core.js` and `scheduler.js`) fully on-device to iOS 18 using Apple Vision (`VNRecognizeTextRequest`) and AVFoundation / MobileVLCKit / WKWebView, with zero third-party OCR dependencies and no app extensions.

### 1. Three Subtitle Sources + Auto Priority
Every player (Local AVPlayer, Universal/VLC, Web, and YouTube) supports:
- **Source 1 — App / YouTube Text Subtitles** (`SubtitleSourceChoice.textSubtitles`): sidecar `.srt`/`.vtt`/`.ass`/`.ssa`, embedded MKV `S_TEXT/*` tracks, AVPlayer legible tracks, YouTube CC, and HTML5/intercepted/DOM web captions.
- **Source 2 — On-Screen OCR** (`SubtitleSourceChoice.screenOCR`): burned-in hardsubs and bitmap image subtitle tracks (PGS / VobSub / DVB).
- **Source 3 — Speech Recognition** (`SubtitleSourceChoice.whisper`): on-device WhisperKit (for local/downloaded files).

**Auto rule (`SubtitleSourceChoice.auto`)**:
1. Prefer Source 1 when available (YouTube always prefers YouTube's own CC).
2. While Source 1 is active, run a low-cost background probe for on-screen text (with VLC's soft-subtitle renderer disabled so soft ASS never causes false positives). If on-screen subtitles are also detected (or an MKV has PGS/VobSub tracks alongside text tracks), keep Source 1 active and show the tappable hint pill:
   `स्क्रीन पर भी सबटाइटल मिले — बदलें?`
3. When Source 1 does not exist, probe for on-screen subtitles (or detect PGS/VobSub tracks in MKV header). If found, switch automatically to Source 2 (OCR).
4. Otherwise fall back to Source 3 (Whisper) on local files.

Switching source or track from either the **player bar menu** or the **fullscreen assistant orb** cancels active tasks, resets `DubEngine`, reloads the dub lines list and caption overlay, and keeps caches isolated per source key (`DubCache`).

---

### 2. On-Screen OCR Pipeline (`OCRCore.swift` & `OnScreenOCR.swift`)

#### Pure OCR Core (`App/OCRCore.swift`, ported from `docs/desktop-reference/ocr-core.js`)
- **`buildTextMask`**: Builds a binary subtitle mask using an integral image of dark outline/shadow pixels (`L <= 72`) within a dynamic radius around white (`mn >= 165, mx - mn <= 80`) or yellow text candidates (`yellowCount > whiteCount * 2.5 && yellowCount > 80`).
- **`cleanMaskRows`**: Groups dense horizontal text runs, merges descenders/i-dots across `<= 4 px` gaps, drops thin noise specks, and recomputes the tight bounding box.
- **`maskSignature` & `sigDiff`**: Coarse `8x8` grid cell counts; Vision OCR is skipped whenever `sigDiff < 0.16`, drastically reducing CPU/battery usage.
- **`maskToOcrCGImage`**: Produces a cropped, padded, upscaled (up to 3× so lines are `>= 34 px` tall) black-text-on-white-background grayscale `CGImage` preserving 1-px dilated font antialiasing.
- **`mergeSameRowLines` & `cleanOcrText`**:
  - Flips Vision's bottom-left normalized bounding boxes to top-left pixel coordinates and merges observations on the same visual row **before** filtering short tokens (so leading `"I"` is never dropped).
  - Normalizes curly quotes/apostrophes, fixes PGS `ü` contraction misreads and spaced contractions, converts a period followed by a lowercase word into a comma, and fixes common `0`/`O` and `l`/`I` confusions.
- **`OCRCueTracker` & `mergeBandCues`**:
  - Tracks start/end boundaries, votes for highest-confidence readings across frames, merges `< 0.6 s` flickers, and drops static logos/watermarks/channel bugs lasting `> 10 s` (immediately discarding them so `safeUntil` never stalls).
  - Top-band cues (top ~20%) are dropped if static `> 10 s`, fewer than 2 non-CJK words, or overlapping any bottom-band cue.
- **`snapCuesToPackets`**: Snaps OCR cue boundaries within `±0.35 s` to exact MKV PGS/VobSub packet timestamps extracted by `SubtitleExtractor.extractMKVImageSubtitlePackets`.

#### Vision Engine & Caching (`App/OnScreenOCR.swift`)
- Uses `VNRecognizeTextRequest` with `usesLanguageCorrection = true`:
  - `.accurate` for ahead-of-playback pre-scans.
  - `.fast` for live ~3 fps capture (auto-upgraded to `.accurate` if the selected non-Latin language requires it).
  - `recognitionLanguages` configured from the `"OCR भाषा"` setting (`Auto` = `en-US`, `hi-IN`, plus detected language, filtered safely against `supportedRecognitionLanguages()`, with `automaticallyDetectsLanguage = true` in Auto mode).
- **Local AVPlayer Pre-Scan (`LocalAssetOCRScanner`)**:
  - `AVAssetImageGenerator` with `.zero` tolerance, `maximumSize = 960×540`, ~4.5 fps (`dt = 0.22 s`), scanning bottom 30% and top 20% bands ahead of the playhead.
  - Streams finalized cues into translation and `DubEngine`'s 40 s pre-synthesis lookahead queue while the playback gate holds until the first stretch + first line's neural audio are ready (target `< 0.2 s` start lag).
  - Supports instant seek re-anchoring via `OCRScanAnchor`.
  - Caches complete scan results per file in `Application Support/ocr-cache/` keyed by SHA-256 of `(fileSize + mtime + head/mid/tail 64 KB + OCR language)` (excluded from iCloud backup).
- **VLC Mode (`VLCDubSession` in `App/UniversalPlayerView.swift`)**:
  - Inspects MKV headers (`SubtitleExtractor.discoverTracks`) to detect PGS/VobSub/DVB image subtitle tracks and extracts packet timestamps (`extractMKVImageSubtitlePackets`).
  - For seekable files, runs an ahead-of-playback ~3 fps (or PGS packet-guided) pre-scan via an offscreen muted `VLCMediaPlayer` + `saveVideoSnapshot(at:withWidth:andHeight:)`, snapping cues to packet times and feeding `DubEngine`'s 40 s prefetch queue.
  - Automatically falls back to live ~3 fps OCR on the active VLC player (`saveVideoSnapshot` with `drawable.drawHierarchy` fallback) if offscreen snapshots are unavailable.
- **Web & YouTube (`WebLiveDubSession` & `YouTubeDubSession`)**:
  - Captures the `<video>` element's bottom 30% (and top 20%) bands at ~3 fps using `WKWebView.takeSnapshot(configuration:)`.
  - Never OCRs VaaniDub's own captions or orb: SwiftUI overlays sit above `WKWebView` (outside snapshot capture), and any visible DOM overlay rects (`#vd-fs-caption`, `#vd-panel`) reported by `web-capture.js` are neutralized with mid-gray (`110`) before masking/OCR.

---

### 3. Unified ASS & SDH Cleanup (`App/SubtitleTextCleaner.swift`)
Applied across all sources (sidecar SRT/VTT/ASS, MKV tracks, AVPlayer legible tracks, YouTube CC, web captions, OCR, and Whisper):
- **ASS**: Parses `[Script Info]` (`PlayResY`) and `[V4+ Styles]` alignments (including MKV `CodecPrivate`). Strips `{...}` override tags, converts `\N`/`\n`/`\h` to spaces, skips vector drawings (`\p1`..`\p9`), and skips signs/titles/top-positioned lines (style matching `Sign`/`Signs`/`Title`/top alignment, `\an7`–`\an9`, legacy `\a5`–`\a7`, or `\pos`/`\move` with `y / PlayResY < 0.35`).
- **SDH**: Strips `[MUSIC]`, `(laughs)`, speaker labels (`JOHN:`, `Dr. Smith:`), and `♪` lyrics before translation and TTS. Tag-only lines are kept with `DubLine.speakable = false` so they still display in captions and the lines list without being translated or dubbed.

---

### 4. Fullscreen Assistant Orb (`App/CommonViews.swift`)
Available in fullscreen across Local, Universal/VLC, Web, and YouTube players:
- Sticky header (`VaaniDub` + active source badge + close button) with its own vertical `ScrollView` constrained to safe-area screen dimensions — fits both portrait and landscape with zero clipping.
- Exposes all app controls: subtitle source + track picker + hint pill, OCR language, dub on/off, dub language, voice, caption mode (`अनुवाद / मूल / दोनों / बंद`), original volume, dub timing offset (`±1.0 s`), speed (`0.5×–2×`), and quick actions (`फाइल खोलें`, `मेरी वीडियो`, `डाउनलोड`, `वेब`, `होम`).

---

## How to Test with the Desktop Test Clips

Transfer the four test clips to the iPhone via AirDrop, Files ("Open in VaaniDub"), or iTunes File Sharing (`Documents/Videos/`). Enable **"डब लैग दिखाओ"** in **सेटिंग** to inspect onset timing and prefetch buffer counts.

### Clip A2 — Hardsub Only (Burned-in Subtitles, No Text Tracks)
1. Open Clip A2 in VaaniDub with **सबटाइटल स्रोत = ऑटो** and **OCR भाषा = ऑटो**.
2. **Expected**:
   - Status briefly probes for on-screen text, switches automatically to **स्रोत: स्क्रीन**, and pre-scans ahead of the playhead.
   - Playback starts once the first OCR cue is translated and neural TTS is pre-synthesized; dub audio starts within `~0.2 s` of each subtitle appearing.
   - Lines starting with `"I"` (e.g. `"I think..."`) keep the `"I"`; curly quotes and period-before-lowercase commas are clean; no logo/watermark junk is spoken.
   - Re-opening Clip A2 starts almost immediately from the Application Support OCR cache + `DubCache`.

### Clip B — Soft ASS Only (Styles, Signs, `\an8` / `\pos`, Vector Drawings, SDH Tags)
1. Open Clip B (`.mkv` opens in VLC mode; `.mp4` + `.ass` sidecar opens in AVPlayer mode) with **स्रोत = ऑटो**.
2. **Expected**:
   - Source badge shows **स्रोत: सबटाइटल**.
   - VLC's internal soft-sub renderer is disabled so soft ASS is NOT mistaken for burned-in screen text — the `"स्क्रीन पर भी सबटाइटल मिले — बदलें?"` hint pill does **not** appear.
   - Sign styles (`Sign`/`Signs`/`Title`), `\an7`–`\an9` / top `\pos` lines, and `\p1` vector drawings are skipped completely.
   - Override tags `{...}` are stripped and `\N` becomes spaces.
   - SDH tags like `[MUSIC]` or `(laughs)` or `♪ ... ♪` appear in captions without being dubbed; speaker labels like `JOHN:` are stripped before translation and TTS.

### Clip D — Text Track + Burned-in Screen Subtitles
1. Open Clip D with **स्रोत = ऑटो**.
2. **Expected**:
   - Auto chooses Source 1 (**स्रोत: सबटाइटल**).
   - After the background OCR probe detects the burned-in subtitles, the hint pill **"स्क्रीन पर भी सबटाइटल मिले — बदलें?"** appears on the player and in the fullscreen orb.
   - Tapping the pill switches to **स्रोत: स्क्रीन**, reloads the dub lines list, caption, and scheduler cleanly, and dubs from the on-screen text.
   - Switching back via the player bar menu or fullscreen orb reloads Source 1 (and if multiple text tracks exist, the track picker switches tracks cleanly).

### Clip C — MKV with PGS (or VobSub) Image Subtitles
1. Open Clip C (`.mkv`, routed to VLC mode) with **स्रोत = ऑटो**.
2. **Expected**:
   - `SubtitleExtractor.discoverTracks` detects the `S_HDMV/PGS` / `S_VOBSUB` track immediately and extracts its packet timestamps.
   - Auto chooses **स्रोत: स्क्रीन** without falling back to Whisper, enables the VLC subtitle track so PGS bitmaps render, pre-scans using packet-guided snapshots (or falls back smoothly to live 3 fps OCR), snaps cues to packet boundaries, and dubs in sync.

### Additional Checks (Fullscreen Orb, Web/YouTube, Bug Bash)
- **Fullscreen Orb (Portrait & Landscape)**: Enter fullscreen on Local, VLC, Web, and YouTube; open the orb panel and rotate between portrait and landscape. Verify the sticky header stays pinned, all 10 sections scroll cleanly without clipping, and quick actions (`फाइल खोलें`, `मेरी वीडियो`, `डाउनलोड`, `वेब`, `होम`) navigate cleanly.
- **Caption Modes**: Cycle `अनुवाद / मूल / दोनों / बंद` in the orb and verify fullscreen captions update live.
- **Timing Offset**: Adjust `±1.0 s` in the orb and verify dub lines shift earlier/later without re-synthesizing cached audio.
- **Seek & Video Switch**: Scrub rapidly multiple times and verify no double/overlapping audio occurs; open another video from Files/Share while a player is open and verify no stale title/lines/audio remain from the previous video.
