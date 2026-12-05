import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// The release key is pinned: one keystore for every build, kept in the CI
// secrets, so an update installs over the previous version instead of forcing
// an uninstall. Without it (a local build, a fork) this falls back to the
// debug key, which is fine for testing and useless for updates.
val keyPropertiesFile = rootProject.file("key.properties")
val keyProperties = Properties().apply {
    if (keyPropertiesFile.exists()) {
        FileInputStream(keyPropertiesFile).use { load(it) }
    }
}
val hasPinnedKey = keyPropertiesFile.exists() &&
    keyProperties.getProperty("storeFile")?.isNotBlank() == true

android {
    namespace = "com.abdo.telegram_backup"
    // permission_handler_android 13 needs API 37 to compile against.
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.abdo.telegram_backup"
        // Flutter 3.50 itself needs API 24; the TDLib prebuilt also needs 21+.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk {
            // His phone is arm64; the old tablet is 32-bit ARM.
            abiFilters += listOf("arm64-v8a", "armeabi-v7a")
        }
    }

    signingConfigs {
        if (hasPinnedKey) {
            create("release") {
                storeFile = file(keyProperties.getProperty("storeFile"))
                storePassword = keyProperties.getProperty("storePassword")
                keyAlias = keyProperties.getProperty("keyAlias")
                keyPassword = keyProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasPinnedKey) {
                signingConfigs.getByName("release")
            } else {
                // No key in this checkout: sign with the debug key so the build
                // still produces an installable APK.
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
