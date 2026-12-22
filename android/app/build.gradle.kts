import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "moe.zako.viewer"
    compileSdk = maxOf(flutter.compileSdkVersion, 37)
    ndkVersion = flutter.ndkVersion

    val keystorePropertiesFile = listOf(
        rootProject.file("keystore.properties"),
        rootProject.file("../keystore.properties"),
    ).firstOrNull { it.exists() }
    val keystoreProperties = Properties()
    if (keystorePropertiesFile != null) {
        FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
    }
    val resolvedStoreFile = if (keystorePropertiesFile != null) {
        val storeFilePath = keystoreProperties.getProperty("storeFile")
        if (!storeFilePath.isNullOrBlank()) {
            listOf(
                file(storeFilePath),
                rootProject.file(storeFilePath),
                rootProject.file("../$storeFilePath"),
            ).firstOrNull { it.exists() }
        } else {
            null
        }
    } else {
        null
    }
    val hasReleaseKeystore = keystorePropertiesFile != null &&
        resolvedStoreFile != null &&
        resolvedStoreFile.exists()

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "moe.zako.viewer"
        minSdk = maxOf(flutter.minSdkVersion, 26)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk {
            abiFilters.clear()
            abiFilters += "arm64-v8a"
        }
    }

    packaging {
        jniLibs {
            excludes += setOf(
                "**/armeabi-v7a/**",
                "**/armeabi/**",
                "**/x86/**",
                "**/x86_64/**",
                "**/riscv64/**",
            )
        }
    }

    signingConfigs {
        create("release") {
            if (hasReleaseKeystore) {
                storeFile = resolvedStoreFile
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                enableV1Signing = true
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            isShrinkResources = false
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
        debug {
            if (hasReleaseKeystore) {
                signingConfig = signingConfigs.getByName("release")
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
    implementation("androidx.webkit:webkit:1.15.0")
}
