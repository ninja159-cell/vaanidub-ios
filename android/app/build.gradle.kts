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
        versionCode = (System.getenv("VD_VERSION_CODE") ?: "1").toInt()
        versionName = "0.6.0"
        ndk { abiFilters += listOf("arm64-v8a") }
    }

    signingConfigs {
        create("sideload") {
            // A development key kept in the repo so updates install over the previous build.
            // For the Play Store use Play App Signing with a private upload key instead.
            storeFile = file("../keystore/vaanidub-sideload.jks")
            storePassword = "vaanidub-sideload"
            keyAlias = "vaanidub"
            keyPassword = "vaanidub-sideload"
        }
    }

    buildTypes {
        release {
            // Shrink + obfuscate the release DEX so the app is harder to reverse-engineer.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            signingConfig = signingConfigs.getByName("sideload")
        }
        debug {
            signingConfig = signingConfigs.getByName("sideload")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    buildFeatures { compose = true }
    packaging {
        jniLibs { useLegacyPackaging = true }
        resources { excludes += "/META-INF/{AL2.0,LGPL2.1,DEPENDENCIES,LICENSE*,NOTICE*}" }
    }
}

dependencies {
    implementation(files("libs/sherpa-onnx-1.13.8.aar"))

    val composeBom = platform("androidx.compose:compose-bom:2024.12.01")
    implementation(composeBom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
    implementation("androidx.webkit:webkit:1.12.1")

    implementation("androidx.media3:media3-exoplayer:1.5.1")
    implementation("androidx.media3:media3-ui:1.5.1")

    implementation("com.google.mlkit:translate:17.0.3")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-play-services:1.9.0")
    implementation("org.apache.commons:commons-compress:1.27.1")
}
