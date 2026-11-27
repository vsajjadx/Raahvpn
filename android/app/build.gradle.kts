import java.util.zip.ZipFile

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val requestedAbis = providers.gradleProperty("target-platform").orNull
    ?.split(",")?.mapNotNull { platform ->
        when (platform) {
            "android-arm" -> "armeabi-v7a"
            "android-arm64" -> "arm64-v8a"
            "android-x64" -> "x86_64"
            else -> null
        }
    }.orEmpty()

val bundledTor = layout.projectDirectory.dir("libs/bundled-tor")

android {
    namespace = "dev.raah.raah"
    compileSdk = flutter.compileSdkVersion
    // Flutter plugins require r28c. The prebuilt libbox AAR is separately built with r28a.
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    packaging {
        // A large embedded Go engine is substantially smaller to download when compressed.
        // Android extracts these libraries once during installation.
        jniLibs.useLegacyPackaging = true
        jniLibs.keepDebugSymbols += "**/libtor.so"
    }

    sourceSets.named("main") {
        jniLibs.srcDir(bundledTor.dir("jni"))
        assets.srcDir(bundledTor.dir("assets"))
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.raah.raah"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        testInstrumentationRunner = "dev.raah.raah.RuntimeProtectionInstrumentation"
        // Dependencies also bundle other ABIs. Match the actual Flutter/core build target.
        if (requestedAbis.isNotEmpty() && !providers.gradleProperty("split-per-abi").orNull.toBoolean()) {
            ndk {
                abiFilters.clear()
                abiFilters.addAll(requestedAbis)
            }
        }
    }

    buildTypes {
        release {
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

dependencies {
    // Built from the exact pinned GPLv3 upstream source, see scripts/build_android_core.sh.
    implementation(files("libs/libbox.aar"))
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
}

tasks.matching { it.name == "preBuild" }.configureEach {
    doFirst {
        val torAbis = requestedAbis.ifEmpty { listOf("arm64-v8a", "armeabi-v7a", "x86_64") }
        val missingTor = torAbis.filter { !bundledTor.file("jni/$it/libtor.so").asFile.isFile }
        check(missingTor.isEmpty()) {
            "Bundled Tor is missing ABI(s): ${missingTor.joinToString()}. Run python3 scripts/fetch_bundled_tor.py android."
        }
        val core = file("libs/libbox.aar")
        check(core.isFile) {
            "Missing VPN engine. Run bash scripts/build_android_core.sh from the project root first."
        }
        ZipFile(core).use { archive ->
            val missing = requestedAbis.filter { archive.getEntry("jni/$it/libbox.so") == null }
            check(missing.isEmpty()) {
                "VPN engine is missing ABI(s): ${missing.joinToString()}. Rebuild scripts/build_android_core.sh for all targets, or select matching Flutter --target-platform values."
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
