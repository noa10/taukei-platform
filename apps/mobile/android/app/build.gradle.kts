plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val tailnetIp = providers.environmentVariable("TAUKEI_TAILNET_IPV4").orElse("").get()
if (tailnetIp.isNotEmpty()) {
    val parts = tailnetIp.split('.')
    require(parts.size == 4 && parts.first() == "100" &&
        parts.all { it.toIntOrNull() in 0..255 && it.toInt().toString() == it } &&
        parts[1].toInt() in 64..127) {
        "TAUKEI_TAILNET_IPV4 must be a canonical IPv4 address in 100.64.0.0/10"
    }
}

android {
    buildFeatures { buildConfig = true }
    namespace = "com.taukei.tauke_merchant"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.taukei.tauke_merchant"
        buildConfigField("String", "TAILNET_IPV4", "\"$tailnetIp\"")
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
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
    testImplementation("junit:junit:4.13.2")
}
