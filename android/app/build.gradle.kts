import java.util.Properties
import org.gradle.api.tasks.Sync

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
val jump3rSources by configurations.creating
val generatedOpenSourceAssets = layout.buildDirectory.dir("generated/openSourceAssets")
val stageJump3rSources by tasks.registering(Sync::class) {
    from(jump3rSources)
    into(generatedOpenSourceAssets.map { it.dir("open_source") })
}

android {
    namespace = "com.drivetuner.drive_tuner"
    compileSdk = 36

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
            // The GitHub release channel intentionally publishes ARM64 APKs.
            // This filters Flutter's runtime libraries without requiring any
            // app-owned NDK or CMake sources.
            abiFilters += "arm64-v8a"
        }
    }

    sourceSets.getByName("main").assets.srcDir(generatedOpenSourceAssets)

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
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.documentfile:documentfile:1.0.1")
    // Pure-Java port of LAME. The app uses only the mp3/mpg core through its
    // primitive-PCM adapter; the desktop javax.sound.sampled facade is unused.
    implementation("de.sciss:jump3r:1.0.5")
    jump3rSources("de.sciss:jump3r:1.0.5:sources")
    // Pure-Java/Kotlin Sonic time-stretching for pitch-preserving speed edits.
    implementation("androidx.media3:media3-common:1.10.1")
    // Official Android playback engine. Clipped MediaItems provide zero-encode
    // structural previews and bounded playback of cached effect renders.
    implementation("androidx.media3:media3-exoplayer:1.10.1")
    testImplementation("junit:junit:4.13.2")
}

tasks.named("preBuild").configure {
    dependsOn(stageJump3rSources)
}
