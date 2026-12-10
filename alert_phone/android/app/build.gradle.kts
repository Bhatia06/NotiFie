plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

dependencies {
    implementation(platform("com.google.firebase:firebase-bom:35.3.0"))
    implementation("com.google.firebase:firebase-messaging")
    implementation("androidx.work:work-runtime:2.10.0")
}

android {
    namespace = "com.example.alert_phone"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion
    buildFeatures { buildConfig = true }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.alert_phone"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        val relayUrl = providers.gradleProperty("relayUrl").orElse("http://127.0.0.1:18080").get()
        require(relayUrl.startsWith("https://") || relayUrl == "http://127.0.0.1:18080") { "Relay URL must use HTTPS" }
        buildConfigField("String", "RELAY_URL", "\"$relayUrl\"")
    }

    buildTypes {
        release {
            require(!gradle.startParameter.taskNames.any { it.contains("release", ignoreCase = true) } || providers.gradleProperty("relayUrl").orNull?.startsWith("https://") == true) {
                "Release builds require -PrelayUrl=https://your-relay"
            }
        }
    }
}

flutter {
    source = "../.."
}
