import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing (I4). Credentials come from android/key.properties
// (git-ignored, see key.properties.example) or CI environment variables.
// No keystore or password ever lives in the repo. Without either, the
// release build falls back to debug signing so local `flutter run
// --release` still works — that artefact must never be shipped. CI
// release jobs set TONGCUT_REQUIRE_RELEASE_SIGNING=true to fail closed.
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}
fun signingValue(property: String, env: String): String? =
    keystoreProperties.getProperty(property)?.takeIf { it.isNotBlank() }
        ?: System.getenv(env)?.takeIf { it.isNotBlank() }

val releaseStoreFile = signingValue("storeFile", "TONGCUT_KEYSTORE_PATH")
val releaseStorePassword =
    signingValue("storePassword", "TONGCUT_KEYSTORE_PASSWORD")
val releaseKeyAlias = signingValue("keyAlias", "TONGCUT_KEY_ALIAS")
val releaseKeyPassword = signingValue("keyPassword", "TONGCUT_KEY_PASSWORD")
val hasReleaseSigning = listOf(
    releaseStoreFile, releaseStorePassword, releaseKeyAlias, releaseKeyPassword
).all { it != null }
val requireReleaseSigning =
    (project.findProperty("tongcutRequireReleaseSigning") as String?)
        ?.toBoolean() == true ||
        System.getenv("TONGCUT_REQUIRE_RELEASE_SIGNING") == "true"
if (requireReleaseSigning && !hasReleaseSigning) {
    throw GradleException(
        "tongcutRequireReleaseSigning=true but no release signing config: " +
            "provide android/key.properties or TONGCUT_KEYSTORE_PATH / " +
            "TONGCUT_KEYSTORE_PASSWORD / TONGCUT_KEY_ALIAS / " +
            "TONGCUT_KEY_PASSWORD (CI secrets, never committed)."
    )
}
if (!hasReleaseSigning) {
    println(
        "WARNING: TongCut release build is DEBUG-signed (no " +
            "key.properties / TONGCUT_* env). Do not distribute it."
    )
}

// Bundled FFmpeg (J2): the LGPL .so set + libffmpeg.so/libffprobe.so
// executables are CI-built artefacts staged into
// src/main/jniLibs/<abi>/ by native/ffmpeg/scripts/stage-android.sh.
// They are git-ignored, never committed. Default ABI is arm64-v8a
// only (the shipped Android build); the emulator CI job overrides
// with TONGCUT_ABIS=x86_64 to prove the same packaging on an x86_64
// emulator. Release builds fail closed when the staged libraries
// are missing, so a release can never silently ship without FFmpeg;
// debug builds only warn (plain `flutter build apk --debug` in
// flutter-ci does not stage FFmpeg). Set
// TONGCUT_REQUIRE_BUNDLED_FFMPEG=true to make any build fail closed,
// or TONGCUT_ALLOW_MISSING_FFMPEG=true to override explicitly.
val tongcutAbis = (project.findProperty("tongcutAbis") as String?)
    ?: System.getenv("TONGCUT_ABIS")
    ?: "arm64-v8a"
val tongcutAbiList = tongcutAbis.split(",").map { it.trim() }
    .filter { it.isNotEmpty() }
val requiredFfmpegLibs = listOf(
    "libffmpeg.so", "libffprobe.so", "libavcodec.so", "libavformat.so",
    "libavfilter.so", "libavdevice.so", "libavutil.so",
    "libswscale.so", "libswresample.so",
)
val missingFfmpegLibs = tongcutAbiList.flatMap { abi ->
    requiredFfmpegLibs.filter { lib ->
        !file("src/main/jniLibs/$abi/$lib").exists()
    }.map { "$abi/$it" }
}
val requireBundledFfmpeg =
    System.getenv("TONGCUT_REQUIRE_BUNDLED_FFMPEG") == "true" ||
        gradle.startParameter.taskNames.any {
            it.contains("Release") || it.contains("release")
        }
val allowMissingFfmpeg =
    System.getenv("TONGCUT_ALLOW_MISSING_FFMPEG") == "true"
if (missingFfmpegLibs.isNotEmpty()) {
    val message = "Bundled FFmpeg libraries missing from " +
        "src/main/jniLibs: ${missingFfmpegLibs.joinToString()}. " +
        "Build them with native/ffmpeg/scripts/build-android.sh " +
        "--with-programs and stage with " +
        "native/ffmpeg/scripts/stage-android.sh (see " +
        "docs/ANDROID_FFMPEG.md), or set " +
        "TONGCUT_ALLOW_MISSING_FFMPEG=true for a UI-only build."
    if (requireBundledFfmpeg && !allowMissingFfmpeg) {
        throw GradleException(message)
    }
    println("WARNING: $message")
}

android {
    namespace = "au.parmtech.tongcut"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "au.parmtech.tongcut"
        // Slice 18: mediapipe_vision's native-assets hook refuses
        // to build below API 28 (Google's MediaPipe library is
        // built for Android 9; bundleFamilyRuntime throws when
        // targetNdkApi < 28). flutter.minSdkVersion is 24, so the
        // app floor itself rises to 28 -- beauty cannot be
        // feature-gated below the hook's build-time floor.
        // Devices on API 24-27 (Android 7-8.1) no longer install.
        minSdk = 28
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        testInstrumentationRunner =
            "androidx.test.runner.AndroidJUnitRunner"
        ndk {
            // clear() first, do NOT use += : the Flutter Gradle
            // plugin's apply() runs before this script body and
            // pre-populates abiFilters with every Flutter ABI
            // (armeabi-v7a, arm64-v8a, x86_64 -- FlutterPlugin
            // configureAbiWithoutSplits), so += was a no-op and
            // the shipped arm64 APK also packaged the other ABIs'
            // native libraries from dependencies (slice 18:
            // package:jni's CMake-built libdartjni.so for armeabi-v7a
            // + x86_64, caught by android-ffmpeg's packaging
            // verify). tongcutAbiList is the whole truth: arm64-v8a
            // by default, TONGCUT_ABIS=x86_64 for the emulator job.
            // A plain `flutter build apk --debug` (flutter-ci) now
            // packages arm64-v8a only, matching the FFmpeg staging;
            // set TONGCUT_ABIS for other-ABI local/emulator builds.
            abiFilters.clear()
            abiFilters.addAll(tongcutAbiList)
        }
    }

    // Slice K (9.4): own NDK signal-capture library
    // (src/main/cpp/tongcut_crash.cpp -> libtongcut_crash.so),
    // armed only under the crash-reporting opt-in. CMake/NDK are
    // already exercised by package:jni's libdartjni.so build.
    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }

    packaging {
        jniLibs {
            // Extract .so files to the native library directory at
            // install time. Required: the bundled FFmpeg executables
            // (libffmpeg.so/libffprobe.so) must exist as real files
            // Android will execute; with compressed/extracted=false
            // packaging they would stay inside the APK and could not
            // be launched as processes.
            useLegacyPackaging = true
        }
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(releaseStoreFile!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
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

dependencies {
    // Share sheet FileProvider (androidx.core, Apache-2.0), pinned.
    implementation("androidx.core:core:1.13.1")
    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
}

// Unmasked-CI fix 2027-01-01: connectedDebugAndroidTest failed
// resolving androidx.test:runner -- androidTest wants 1.6.2 but
// consistent resolution pinned {strictly 1.3.0} from the debug
// runtime classpath (transitive via a Flutter plugin). Force
// one version everywhere so the connected tests can build.
configurations.configureEach {
    resolutionStrategy {
        force("androidx.test:runner:1.6.2")
    }
}
