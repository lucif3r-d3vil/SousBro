import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing. The key settings (storeFile, storePassword, keyAlias, keyPassword) live outside
// the repo: point SOUSBRO_KEY_PROPERTIES at them, or put a git-ignored android/key.properties here.
// Without either, release builds are signed with the debug key (fine for CI and local testing, not
// for publishing). See app/README.md "Release builds".
val releaseKeyFile: File? = (System.getenv("SOUSBRO_KEY_PROPERTIES")?.takeIf { it.isNotBlank() }
    ?.let { file(it.replaceFirst(Regex("^~"), System.getProperty("user.home"))) }
    ?: rootProject.file("key.properties"))
    .takeIf { it.isFile }
val releaseKey = releaseKeyFile?.let { f -> Properties().apply { f.inputStream().use { load(it) } } }
if (releaseKey == null) {
    logger.warn(
        "\n*** SousBro: no release key (SOUSBRO_KEY_PROPERTIES or android/key.properties). " +
            "Release builds are signed with the DEBUG key: do not publish them. ***\n",
    )
}

android {
    namespace = "dev.sousbro.app"
    // Compile against API 37 (platform "android-37.0"), as some plugins do.
    compileSdk = 37
    compileSdkMinor = 0
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.sousbro.app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    packaging {
        // youtubedl-android runs Python from the native lib dir: libs must be extracted on install.
        jniLibs {
            useLegacyPackaging = true
            // libpython.zip.so is a zip archive with a .so name: don't try to strip it.
            keepDebugSymbols += "**/libpython.zip.so"
        }
    }

    signingConfigs {
        if (releaseKey != null) {
            create("release") {
                // storeFile is resolved relative to the properties file, so it can sit next to it.
                storeFile = releaseKeyFile!!.parentFile.resolve(
                    releaseKey.getProperty("storeFile").replaceFirst(Regex("^~"), System.getProperty("user.home")),
                )
                storePassword = releaseKey.getProperty("storePassword")
                keyAlias = releaseKey.getProperty("keyAlias")
                keyPassword = releaseKey.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (releaseKey != null) "release" else "debug")
            // R8 is off: youtubedl-android ships no keep rules and parses JSON with Jackson
            // (reflection), and its Python runs via JNI/ProcessBuilder. Revisit with keep rules.
            isMinifyEnabled = false
            isShrinkResources = false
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

// Video import engine (yt-dlp + Python). Pinned in one place; see lib/import/video/.
// Upgrading: bump this version, build, and run a YouTube + Instagram import on a device.
val youtubedlAndroidVersion = "0.18.1"

// On-device OCR for the no-AI-video fallback (Apache-2.0). Pinned; from JitPack (see build.gradle.kts).
val tesseract4androidVersion = "4.9.0"

dependencies {
    implementation("io.github.junkfood02.youtubedl-android:library:$youtubedlAndroidVersion")
    implementation("cz.adaptech.tesseract4android:tesseract4android:$tesseract4androidVersion")
    // Automatic backups run in the background (Apache-2.0).
    implementation("androidx.work:work-runtime:2.10.1")
    // JVM unit tests (./gradlew testDebugUnitTest); not shipped in the APK.
    testImplementation("junit:junit:4.13.2")
}
