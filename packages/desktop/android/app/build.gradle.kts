plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.listenjar.desktop"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.listenjar.desktop"
        // Flutter's floor, Android 7.0 (API 24), which every plugin's is at
        // or under. Its engine can't load before Android 6.0: libflutter.so has
        // only a GNU hash table, which Android's linker reads from 6.0.
        // Passkeys come with Android 9 (API 28): before it sign-in offers
        // Google and the password (lib/passkey_prompt.dart).
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // pubspec.yaml's build number, the same in every ABI's APK (tool/release.dart): the
        // updater (lib/apk_updates.dart) compares it with the manifest's build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // The URL scheme the sign-in page opens the app with (appScheme in
        // lib/config.dart); debug builds use their own.
        manifestPlaceholders["urlScheme"] = "listenjar"
    }

    // Listenjar's one release key, a PKCS12 keystore whose store password is
    // also the key's, and the only key release builds are signed with.
    // Android installs an update only over an APK signed with the same key,
    // and listenjar.com's passkeys accept only its certificate (passkeys.ts):
    // never replace it. CI names it in ANDROID_KEYSTORE_PATH,
    // ANDROID_KEYSTORE_PASSWORD and ANDROID_KEY_ALIAS; a Mac with
    // ~/.secrets/listenjar/desktop-signing/android needs none of them
    // (DEVELOPMENT.md's "Releases").
    signingConfigs {
        create("release") {
            val secrets = File(System.getProperty("user.home"), ".secrets/listenjar/desktop-signing/android")
            fun env(name: String) = System.getenv(name)?.takeIf { it.isNotEmpty() }
            storeFile = file(env("ANDROID_KEYSTORE_PATH") ?: "$secrets/release.p12")
            storeType = "pkcs12"
            storePassword = env("ANDROID_KEYSTORE_PASSWORD")
                ?: File(secrets, "keystore-password").takeIf { it.exists() }?.readText()?.trim()
            keyAlias = env("ANDROID_KEY_ALIAS") ?: "listenjar"
            keyPassword = storePassword
        }
    }

    buildTypes {
        debug {
            // Its own app beside an installed release: its own data and links.
            applicationIdSuffix = ".dev"
            manifestPlaceholders["urlScheme"] = "listenjar-dev"
        }
        release {
            signingConfig = signingConfigs.getByName("release")
        }
    }
}

// Compressed native libraries in the release APKs, over half of each
// download: they are sideloaded from GitHub (lib/apk_updates.dart), which
// serves them as is, where Play would compress them. Android extracts them on
// install instead of mapping them from the APK. tool/release.dart makes an APK
// per ABI of it, so each carries one set of them (15 MB for arm64).
androidComponents {
    onVariants(selector().withBuildType("release")) {
        it.packaging.jniLibs.useLegacyPackaging.set(true)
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
