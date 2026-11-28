# VaaniDub R8 / ProGuard rules.
#
# The release build is shrunk and obfuscated so the app's logic (the dub engine,
# the live-capture pipeline) is not trivially readable after decompiling the APK.
# This is the Android-native equivalent of what the "stop reverse engineering"
# tools do; R8 ships with the Android toolchain and actually rewrites the DEX.
#
# The keeps below protect the few things that are looked up by name at runtime and
# would break if renamed.

# --- WebView <-> JavaScript bridge (methods are called by name from our JS) ---
-keepclassmembers class * {
    @android.webkit.JavascriptInterface <methods>;
}

# --- sherpa-onnx: JNI. The native .so resolves these classes and fields by name. ---
-keep class com.k2fsa.sherpa.onnx.** { *; }
-keepclasseswithmembernames class * {
    native <methods>;
}

# --- ML Kit translate: dynamic model loading / reflection ---
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.internal.mlkit_translate.** { *; }
-dontwarn com.google.mlkit.**

# --- Media3 / ExoPlayer and AndroidX ship their own consumer rules; silence stray warnings ---
-dontwarn org.apache.commons.compress.**

# Keep source-free stack traces readable enough to map crash reports if needed.
-renamesourcefileattribute SourceFile
-keepattributes SourceFile,LineNumberTable
