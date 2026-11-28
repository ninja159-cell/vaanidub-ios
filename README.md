# VaaniDub for iPhone (v0.1)

Watch any video in your own language: Hindi, English, Japanese or Chinese. Everything runs on the phone.

## What it does
- **YouTube link**: the video plays inside the app. It is dubbed from YouTube's captions and YouTube's own translation; when YouTube can't translate, Apple Translation on the phone does it.
- **Any other link**: the site opens in the in-app browser. If the page has a direct video file, a "डब करें" (Dub) button appears and the video is downloaded and dubbed. Direct `.mp4`/`.mov` links download straight away.
- **Telegram / Files**: Share → VaaniDub, or "Save to Files" and then "फाइल से चलाएँ" (Play from file) in the app.
- **Videos without captions**: Whisper on the phone listens to the speech, Apple Translation translates it, and the iPhone voices speak it. The model downloads once and then works offline.
- **Hindi**: the desktop VaaniDub's Hinglish rules turn formal Hindi into everyday Hindi (प्लीज़, प्रॉब्लम, थैंक यू).
- **"किरदार के हिसाब से" (per-character voices)**: for file videos, the voice is picked from the speaker's pitch (deep man / young man / woman / girl).

## Requirements
- iPhone with iOS 18 or later (Apple Translation needs iOS 18)
- The first time: internet to download the Whisper model (≈150–630 MB) and the translation languages

## Build (GitHub Actions, no Mac needed)
Pushing to `main` builds `.github/workflows/ios.yml` on a macOS runner and produces an unsigned `VaaniDub.ipa` (artifact + pre-release).

## Installing on the iPhone (from a Windows laptop)
1. On the laptop, install **iTunes (the version from apple.com, not the Microsoft Store one)** and **Sideloadly** (sideloadly.io).
2. Connect the iPhone by USB and tap "Trust This Computer".
3. In Sideloadly, choose `VaaniDub.ipa` and enter your Apple ID. Enter the password yourself. Click Start.
4. iPhone: Settings → Privacy & Security → **Developer Mode** → On (the phone restarts).
5. iPhone: Settings → General → VPN & Device Management → your Apple ID → **Trust**.
6. With a free Apple ID the app stops working after 7 days: open Sideloadly and install again (turn on its auto-refresh to make this easier).

## Project layout
- `project.yml`: XcodeGen project (WhisperKit from argmax-oss-swift)
- `App/*.swift`: SwiftUI app (DubEngine = timing, ducking and slowing; LocalDubSession = Whisper → Translation → voice; YouTubeDub = WKWebView + captions)
- `App/Resources/js` (copied into the app as `js/`): `tracks.js`, `captions.js` and `hinglish.js` are the desktop app's files, unchanged; `yt-hook.js` and `yt-page.js` are for the YouTube page; `web-find.js` is for other sites

## VaaniDub's own Hindi voices (private)
The 5 Vaani voices (narrator man, deep man, young man, woman, girl) come from VaaniDub's own Piper model. That model is for personal use only, so it is **not** in this repo or in the public IPA. It is added on the owner's computer before installing (`scripts/inject_voices.py`), into a `voices/` folder inside the app (packs: rohan, pratham — real recorded Hindi men, CC BY-NC-SA / IndicTTS licence — and vaani). Without it, the app uses the iPhone voices.

## Android app (`android/`)
Kotlin + Jetpack Compose, built by `.github/workflows/android.yml` into `VaaniDub.apk` (release `android-<n>`). It does the same job as the iPhone app:
- YouTube and other links in a WebView; the JS in `App/Resources/js` is shared with the iPhone app.
- Share from Telegram, WhatsApp or the gallery → VaaniDub.
- Silero VAD + Whisper (sherpa-onnx) on the phone for videos without captions.
- Google ML Kit translation on the phone.
- Voices: the Android voices (Google TTS, male and female), plus voice packs imported as a zip in Settings (sherpa-onnx VITS).

The APK is signed with a development key kept in `android/keystore/`, so new builds install over old ones. For the Play Store, create a private upload key and use Play App Signing.
