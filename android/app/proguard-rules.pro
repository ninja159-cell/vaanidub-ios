# VaaniDub R8 / ProGuard rules (full mode).

# --- WebView <-> JavaScript bridge (called by name from shared JS) ---
-keepclassmembers class * {
    @android.webkit.JavascriptInterface <methods>;
}

# --- sherpa-onnx: JNI native bindings ---
-keep class com.k2fsa.sherpa.onnx.** { *; }
-keepclasseswithmembernames class * {
    native <methods>;
}

# --- ML Kit Translate & Text Recognition (unbundled Play Services) ---
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.internal.mlkit_translate.** { *; }
-keep class com.google.android.gms.internal.mlkit_vision_text_common.** { *; }
-keep class com.google.android.gms.internal.mlkit_vision_text_bundled_common.** { *; }
-dontwarn com.google.mlkit.**
-dontwarn com.google.android.gms.**

# --- Apache Commons Compress optional codecs not used by tar.bz2 ---
-dontwarn org.apache.commons.compress.**
-dontwarn com.github.luben.zstd.**
-dontwarn org.tukaani.xz.**
-dontwarn org.brotli.**

# Keep clean stack traces for crash diagnostics
-renamesourcefileattribute SourceFile
-keepattributes SourceFile,LineNumberTable
