import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseSigningFile = rootProject.file("key.properties")
val releaseSigning = Properties().apply {
    if (releaseSigningFile.exists()) releaseSigningFile.inputStream().use { load(it) }
}
val unsignedRelease = providers.gradleProperty("unsignedRelease").orNull == "true"

android {
    namespace = "app.altriayu.jellume"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    buildFeatures {
        resValues = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "app.altriayu.jellume"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    flavorDimensions += "distribution"
    productFlavors {
        create("direct") {
            dimension = "distribution"
            // Keep the installed self-distributed app and its data updatable.
            resValue("string", "app_name", "Jellume")
        }
        create("play") {
            dimension = "distribution"
            applicationId = "app.altriayu.jellume.play"
            resValue("string", "app_name", "Jellume Play")
        }
    }

    signingConfigs {
        create("release") {
            if (listOf("storeFile","storePassword","keyAlias","keyPassword").all { !releaseSigning.getProperty(it).isNullOrBlank() }) {
                storeFile = rootProject.file(releaseSigning.getProperty("storeFile"))
                storePassword = releaseSigning.getProperty("storePassword")
                keyAlias = releaseSigning.getProperty("keyAlias")
                keyPassword = releaseSigning.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        matching { it.name == "debug" || it.name == "profile" }.configureEach {
            if (providers.gradleProperty("performanceTest").orNull == "true") {
                applicationIdSuffix = ".performance"
            }
        }
        release {
            signingConfig = if (unsignedRelease) null else signingConfigs.getByName("release")
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

androidComponents {
    onVariants(selector().withBuildType("release")) { variant ->
        // Flutter adds multiple default ABI filters, and --target-platform only
        // limits its AOT output. Also exclude other ABIs from plugin JNI libs.
        // Scope this to release so debug/profile can still run on emulators.
        val requested = providers.gradleProperty("target-platform").orNull?.split(",").orEmpty()
        val abis = mapOf("android-arm" to "armeabi-v7a", "android-arm64" to "arm64-v8a", "android-x64" to "x86_64")
        if (requested.isNotEmpty()) {
            for ((platform, abi) in abis) {
                if (platform !in requested) variant.packaging.jniLibs.excludes.add("**/$abi/**")
            }
        }
    }
}

// Flutter's generated libapp.so can change while AGP's project JNI merge is
// incorrectly considered up-to-date (observed with Flutter 3.44 / AGP 9).
// Refresh this small merge on release/profile builds so an old Dart program cannot
// survive behind an updated APK versionCode. Keep Flutter's task dependencies.
tasks.configureEach {
    if (name.matches(Regex("merge.*(Release|Profile)JniLibFolders"))) {
        outputs.upToDateWhen { false }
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
