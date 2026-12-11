import java.util.Properties

plugins {
    id("com.android.application")
    // START: FlutterFire Configuration
    id("com.google.gms.google-services")
    // END: FlutterFire Configuration
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// ------------------------------------------------------------------------------
// Google Maps Android API key — read from (in priority order):
//   1. android/local.properties   (git-ignored, local dev)  -> GOOGLE_MAPS_ANDROID_API_KEY
//   2. Environment variable       (CI, e.g. Codemagic)      -> GOOGLE_MAPS_ANDROID_API_KEY
// Injected into AndroidManifest.xml via the ${googleMapsApiKey} placeholder.
// Never hardcode the key in the manifest: it is version-controlled.
// ------------------------------------------------------------------------------
val localProperties = Properties().apply {
    val localPropertiesFile = rootProject.file("local.properties")
    if (localPropertiesFile.exists()) {
        localPropertiesFile.inputStream().use { load(it) }
    }
}

val keystoreProperties = Properties().apply {
    val keystorePropertiesFile = rootProject.file("key.properties")
    if (keystorePropertiesFile.exists()) {
        keystorePropertiesFile.inputStream().use { load(it) }
    }
}

val googleMapsApiKey: String =
    localProperties.getProperty("GOOGLE_MAPS_ANDROID_API_KEY")
        ?: System.getenv("GOOGLE_MAPS_ANDROID_API_KEY")
        ?: ""

if (googleMapsApiKey.isEmpty()) {
    logger.warn(
        "[SwiftRide] GOOGLE_MAPS_ANDROID_API_KEY is not set. Google Maps will render " +
            "a blank canvas on Android. Add it to android/local.properties or the " +
            "environment. The in-app map engine toggle falls back to OpenStreetMap tiles."
    )
}

android {
    namespace = "com.dartnexuslab.swiftride"
    compileSdk = maxOf(flutter.compileSdkVersion, 34)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // Unique Application ID matching iOS bundle identifier
        applicationId = "com.dartnexuslab.swiftride"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        multiDexEnabled = true
        resourceConfigurations += listOf("en", "ur")
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // Resolved above from android/local.properties or the environment.
        // Kept out of version control on purpose.
        manifestPlaceholders["googleMapsApiKey"] = googleMapsApiKey
    }

    signingConfigs {
        create("release") {
            val keyAliasProp = keystoreProperties.getProperty("keyAlias")
            val keyPasswordProp = keystoreProperties.getProperty("keyPassword")
            val storePasswordProp = keystoreProperties.getProperty("storePassword")
            val storeFileProp = keystoreProperties.getProperty("storeFile")

            if (storeFileProp != null) {
                keyAlias = keyAliasProp
                keyPassword = keyPasswordProp
                storePassword = storePasswordProp
                val keystoreFile = file(storeFileProp)
                storeFile = if (keystoreFile.exists()) keystoreFile else rootProject.file(storeFileProp)
            }
        }
    }

    buildTypes {
        release {
            val hasReleaseKeystore = keystoreProperties.getProperty("storeFile") != null
            signingConfig = if (hasReleaseKeystore) {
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

    bundle {
        abi { enableSplit = true }
        density { enableSplit = true }
        language { enableSplit = true }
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
    implementation("androidx.activity:activity-ktx:1.9.3")
    implementation("androidx.credentials:credentials:1.3.0")
    implementation("androidx.credentials:credentials-play-services-auth:1.3.0")
    implementation("com.google.android.libraries.identity.googleid:googleid:1.1.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")
    implementation("com.google.firebase:firebase-appcheck-playintegrity:18.0.0")
    implementation("com.google.android.gms:play-services-maps:19.0.0")
    implementation("com.google.android.gms:play-services-location:21.3.0")
    implementation("com.google.firebase:firebase-database:21.0.0")
    implementation("com.google.firebase:firebase-firestore:25.1.2")
    implementation("com.google.firebase:firebase-messaging:24.1.0")
    implementation("com.android.installreferrer:installreferrer:2.2")
}
