plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val uploadStore = System.getenv("ANDROID_UPLOAD_KEYSTORE")
val signingReady = !uploadStore.isNullOrBlank()

android {
    namespace = "com.kcmrshll9.milesbykc"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.kcmrshll9.milesbykc"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 26
        targetSdk = 36
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    if (signingReady) {
        signingConfigs.create("upload") {
            storeFile = file(uploadStore!!)
            storePassword = System.getenv("ANDROID_UPLOAD_STORE_PASSWORD")
                ?: error("Missing upload keystore password")
            keyAlias = System.getenv("ANDROID_UPLOAD_KEY_ALIAS")
                ?: error("Missing upload key alias")
            keyPassword = System.getenv("ANDROID_UPLOAD_KEY_PASSWORD")
                ?: error("Missing upload key password")
        }
    }

    buildTypes {
        debug {
            applicationIdSuffix = ".dev"
            versionNameSuffix = "-test"
        }
        release {
            // Review builds are unsigned. Store signing uses protected secrets.
            // Never silently sign a Play release with the Android debug key.
            signingConfig = if (signingReady) signingConfigs.getByName("upload") else null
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
