import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseProperties = Properties()
val releasePropertiesFile = rootProject.file("key.properties")
if (releasePropertiesFile.exists()) {
    releasePropertiesFile.inputStream().use(releaseProperties::load)
}

fun releaseProperty(name: String, envName: String): String? =
    (releaseProperties.getProperty(name) ?: providers.environmentVariable(envName).orNull)
        ?.trim()
        ?.takeIf { it.isNotEmpty() }

val releaseStoreFilePath = releaseProperty("storeFile", "DRIVETUNER_STORE_FILE")
val releaseStorePassword = releaseProperty("storePassword", "DRIVETUNER_STORE_PASSWORD")
val releaseKeyAlias = releaseProperty("keyAlias", "DRIVETUNER_KEY_ALIAS")
val releaseKeyPassword = releaseProperty("keyPassword", "DRIVETUNER_KEY_PASSWORD")
val hasReleaseSigning =
    releaseStoreFilePath != null &&
        releaseStorePassword != null &&
        releaseKeyAlias != null &&
        releaseKeyPassword != null
val isReleaseBundleTask = gradle.startParameter.taskNames.any {
    it.contains("bundleRelease", ignoreCase = true)
}

android {
    namespace = "com.drivetuner.drive_tuner"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        applicationId = "com.drivetuner.drive_tuner"
        minSdk = maxOf(26, flutter.minSdkVersion)
        targetSdk = 35
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk {
            abiFilters += "arm64-v8a"
        }
        externalNativeBuild {
            cmake {
                abiFilters += "arm64-v8a"
            }
        }
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
        }
    }

    signingConfigs {
        create("release") {
            if (hasReleaseSigning) {
                storeFile = rootProject.file(releaseStoreFilePath!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            if (!hasReleaseSigning && isReleaseBundleTask) {
                throw GradleException(
                    "Release signing is not configured. Create android/key.properties " +
                        "from key.properties.example, or set DRIVETUNER_STORE_FILE, " +
                        "DRIVETUNER_STORE_PASSWORD, DRIVETUNER_KEY_ALIAS, and " +
                        "DRIVETUNER_KEY_PASSWORD."
                )
            }
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            ndk {
                debugSymbolLevel = "SYMBOL_TABLE"
            }
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.documentfile:documentfile:1.0.1")
}
