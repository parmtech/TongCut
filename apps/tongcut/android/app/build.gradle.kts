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
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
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
