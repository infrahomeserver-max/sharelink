plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "dev.sharelink.sharelink_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "dev.sharelink.sharelink_app"
        // Android 10, the first with a Downloads folder that needs no permission.
        minSdk = 29
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // Our own key, which only a tag's build in CI has. See docs/RELEASING.md.
    signingConfigs {
        val password = System.getenv("ANDROID_KEYSTORE_PASSWORD").orEmpty()
        if (password.isNotEmpty()) {
            create("release") {
                storeFile = file(System.getenv("ANDROID_KEYSTORE"))
                storePassword = password
                keyAlias = "sharelink"
                keyPassword = password
            }
        }
    }

    buildTypes {
        release {
            // Every other build has a debug key, a different one on each computer, so an
            // update of a test build needs the old version removed first.
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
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
