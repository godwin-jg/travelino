import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

fun loadProperties(name: String): Properties {
    val props = Properties()
    val f = rootProject.file(name)
    if (f.exists()) f.inputStream().use { props.load(it) }
    return props
}

// Release signing comes from android/key.properties (untracked, see
// android/key.properties.example): storeFile, storePassword, keyAlias, keyPassword.
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = loadProperties("key.properties")

// Google Maps SDK key: android/local.properties (untracked), then the
// GOOGLE_MAPS_API_KEY environment variable, then -PGOOGLE_MAPS_API_KEY / the
// user-level ~/.gradle/gradle.properties. Never put it in a tracked file.
val mapsApiKey: String =
    loadProperties("local.properties").getProperty("GOOGLE_MAPS_API_KEY")
        ?: System.getenv("GOOGLE_MAPS_API_KEY")
        ?: project.findProperty("GOOGLE_MAPS_API_KEY")?.toString()
        ?: ""

android {
    namespace = "com.travelino.travelino"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.travelino.travelino"
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        manifestPlaceholders["GOOGLE_MAPS_API_KEY"] = mapsApiKey
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                fun prop(key: String): String =
                    requireNotNull(keystoreProperties.getProperty(key)) {
                        "android/key.properties is missing '$key'"
                    }
                keyAlias = prop("keyAlias")
                keyPassword = prop("keyPassword")
                storeFile = file(prop("storeFile"))
                storePassword = prop("storePassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                // Only so `flutter run --release` works on a dev machine. Play
                // Console rejects debug-signed bundles.
                if (gradle.startParameter.taskNames.any { it.contains("release", ignoreCase = true) }) {
                    logger.warn(
                        "WARNING: android/key.properties not found - the release build is " +
                            "signed with the DEBUG key and cannot be uploaded to Play.",
                    )
                }
                signingConfigs.getByName("debug")
            }
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
