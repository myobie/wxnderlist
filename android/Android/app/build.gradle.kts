import java.util.Properties

plugins {
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.android.application)
    id("skip-build-plugin")
}

skip {
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.fromTarget(libs.versions.jvm.get().toString())
    }
}

android {
    namespace = group as String
    compileSdk = libs.versions.android.sdk.compile.get().toInt()
    compileOptions {
        sourceCompatibility = JavaVersion.toVersion(libs.versions.jvm.get())
        targetCompatibility = JavaVersion.toVersion(libs.versions.jvm.get())
    }
    packaging {
        jniLibs {
            pickFirsts.add("**/*.so")
            // Compressed: Swift's libraries are most of the app.
            useLegacyPackaging = true
        }
    }

    // Strips the libraries' debug symbols, with the NDK in Swift's Android SDK. Without its exact
    // version Gradle ignores it, and strips nothing.
    File(System.getProperty("user.home"), "Library/org.swift.swiftpm/swift-sdks").listFiles().orEmpty()
        .map { File(it, "swift-android") }.flatMap { it.listFiles().orEmpty().toList() }
        .firstOrNull { it.name.startsWith("android-ndk") }?.let { ndk ->
            ndkPath = ndk.path
            File(ndk, "source.properties").readLines().firstOrNull { it.startsWith("Pkg.Revision") }
                ?.let { ndkVersion = it.substringAfter("=").trim() }
        }

    defaultConfig {
        minSdk = libs.versions.android.sdk.min.get().toInt()
        targetSdk = libs.versions.android.sdk.compile.get().toInt()
        // Skip's plugin takes the id and versions from Skip.env; the id there is a placeholder.
        // bin/android passes the real one (WX_BUNDLE_ID in Signing.local.xcconfig, as on the iPhone).
        System.getenv("WX_BUNDLE_ID")?.takeIf { it.isNotEmpty() }?.let { applicationId = it }
        // bin/android-release: the version, a build number that goes up with every release, and where the
        // app looks for a newer one (Updates.kt). Empty, as in any other build: it never looks.
        System.getenv("WX_ANDROID_BUILD")?.toIntOrNull()?.let { versionCode = it }
        System.getenv("WX_ANDROID_VERSION")?.takeIf { it.isNotEmpty() }?.let { versionName = it }
        buildConfigField("String", "UPDATES", "\"" + (System.getenv("WX_ANDROID_UPDATES") ?: "") + "\"")
    }

    buildFeatures {
        buildConfig = true
    }

    lint {
        disable.add("Instantiatable")
        disable.add("MissingPermission")
    }

    dependenciesInfo {
        // Disables dependency metadata when building APKs.
        includeInApk = false
        // Disables dependency metadata when building Android App Bundles.
        includeInBundle = false
    }

    // The app's own key, made once by bin/android-key and kept outside the repository. Without it a release
    // is signed with this Mac's debug key: fine to try, never to give out (bin/android-release refuses it).
    signingConfigs {
        val keystorePropertiesFile = File(System.getProperty("user.home"), (System.getenv("WX_ANDROID_KEY_DIR") ?: ".config/wxnderlist/android") + "/keystore.properties")
        create("release") {
            if (keystorePropertiesFile.isFile) {
                val keystoreProperties = Properties()
                keystoreProperties.load(keystorePropertiesFile.inputStream())
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            } else {
                // when there is no keystore.properties file, fall back to signing with debug config
                keyAlias = signingConfigs.getByName("debug").keyAlias
                keyPassword = signingConfigs.getByName("debug").keyPassword
                storeFile = signingConfigs.getByName("debug").storeFile
                storePassword = signingConfigs.getByName("debug").storePassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
            // Every phone it runs well on, and the emulator on Apple's chips.
            ndk { abiFilters += "arm64-v8a" }
            isMinifyEnabled = true
            isShrinkResources = true
            isDebuggable = false // can be set to true for debugging release build, but needs to be false when uploading to store
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
}

dependencies {
    // Scan Document (FilePick.kt): Google's scanner, run on the phone by Play services.
    implementation("com.google.android.gms:play-services-mlkit-document-scanner:16.0.0")
}
