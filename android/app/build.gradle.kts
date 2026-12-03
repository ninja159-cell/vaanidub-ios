import java.util.Base64

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "com.vaanidub.app"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.vaanidub.app"
        minSdk = 26
        targetSdk = 35
        versionCode = (System.getenv("VD_VERSION_CODE") ?: "3").toInt()
        versionName = "1.2.0"
        ndk { abiFilters += listOf("arm64-v8a") }
        resourceConfigurations += listOf("hi", "en")
    }

    signingConfigs {
        create("release") {
            val ksB64 = System.getenv("VD_KEYSTORE_B64")?.trim()
            val ksPass = System.getenv("VD_KEYSTORE_PASS")
            val alias = System.getenv("VD_KEY_ALIAS")
            val keyPass = System.getenv("VD_KEY_PASS")
            if (!ksB64.isNullOrEmpty() && !ksPass.isNullOrEmpty() && !alias.isNullOrEmpty() && !keyPass.isNullOrEmpty()) {
                val tmpKs = file("${layout.buildDirectory.get().asFile}/tmp/vd-release.jks")
                tmpKs.parentFile.mkdirs()
                tmpKs.writeBytes(Base64.getMimeDecoder().decode(ksB64))
                storeFile = tmpKs
                storePassword = ksPass
                keyAlias = alias
                keyPassword = keyPass
            } else {
                // Fallback to the local sideload key when CI signing secrets are not set.
                storeFile = file("../keystore/vaanidub-sideload.jks")
                storePassword = "vaanidub-sideload"
                keyAlias = "vaanidub"
                keyPassword = "vaanidub-sideload"
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            signingConfig = signingConfigs.getByName("release")
        }
        debug {
            signingConfig = signingConfigs.getByName("release")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    testOptions {
        unitTests {
            isIncludeAndroidResources = true
            all {
                it.systemProperty("roborazzi.test.record", "true")
                it.maxHeapSize = "3g"
            }
        }
    }
    packaging {
        jniLibs {
            useLegacyPackaging = true
            excludes += listOf("**/armeabi-v7a/**", "**/x86/**", "**/x86_64/**")
        }
        resources {
            excludes += setOf(
                "/META-INF/{AL2.0,LGPL2.1,DEPENDENCIES,LICENSE*,NOTICE*}",
                "/META-INF/*.kotlin_module",
                "kotlin/**/*.kotlin_builtins",
                "DebugProbesKt.bin"
            )
        }
    }
}

dependencies {
    implementation(files("libs/sherpa-onnx-1.13.8.aar"))

    val composeBom = platform("androidx.compose:compose-bom:2024.12.01")
    implementation(composeBom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
    implementation("androidx.webkit:webkit:1.12.1")
    // Installs the Compose/AndroidX baseline profiles on first launch (sideloaded APKs get no
    // Play cloud profiles): smoother scrolling and faster start-up, less CPU = less heat.
    implementation("androidx.profileinstaller:profileinstaller:1.4.1")

    implementation("androidx.media3:media3-exoplayer:1.5.1")
    implementation("androidx.media3:media3-ui:1.5.1")

    // On-device translation (downloads language models on demand)
    implementation("com.google.mlkit:translate:17.0.3")

    // Unbundled Play-services ML Kit Text Recognition (keeps APK small; Latin + Devanagari)
    implementation("com.google.android.gms:play-services-mlkit-text-recognition:19.0.1")
    implementation("com.google.android.gms:play-services-mlkit-text-recognition-devanagari:16.0.1")

    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-play-services:1.9.0")
    implementation("org.apache.commons:commons-compress:1.27.1")

    // Screenshot tests of the UI (rendered on the JVM with Robolectric, no phone needed)
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.14.1")
    testImplementation("androidx.test:core:1.6.1")
    testImplementation("io.github.takahirom.roborazzi:roborazzi:1.32.2")
    testImplementation("io.github.takahirom.roborazzi:roborazzi-compose:1.32.2")
    testImplementation(composeBom)
    testImplementation("androidx.compose.ui:ui-test-junit4")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
}
