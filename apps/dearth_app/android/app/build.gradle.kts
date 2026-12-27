import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing (SPEC §15.1): android/key.properties (never committed) or the
// DEARTH_KEYSTORE* environment variables in CI. Release/profile builds fail
// closed without one (CI-4); only an explicit DEARTH_ALLOW_DEBUG_SIGNING=1
// or -Pdearth.allowDebugSigning=true (non-release CI builds and local
// experiments) falls back to the debug key. Debug builds never need it.
val keystoreProps = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}
fun signingValue(prop: String, env: String): String? = keystoreProps.getProperty(prop) ?: System.getenv(env)

val keystoreStoreFile = signingValue("storeFile", "DEARTH_KEYSTORE_PATH")
val hasReleaseSigning = keystoreStoreFile != null
val allowDebugSigning = System.getenv("DEARTH_ALLOW_DEBUG_SIGNING") == "1" ||
    providers.gradleProperty("dearth.allowDebugSigning").orNull == "true"

android {
    namespace = "app.dearth"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // Fixed before the first install on a frame: FreeKiosk targets it (PROGRESS 2026-10-02).
        applicationId = "app.dearth"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (keystoreStoreFile != null) {
            create("release") {
                this.storeFile = file(keystoreStoreFile)
                storePassword = signingValue("storePassword", "DEARTH_KEYSTORE_PASSWORD")
                keyAlias = signingValue("keyAlias", "DEARTH_KEY_ALIAS")
                keyPassword = signingValue("keyPassword", "DEARTH_KEY_PASSWORD")
            }
        }
    }

    lint {
        // The Android CI job runs :app:lintRelease. Keep it focused on API-level
        // compatibility against minSdk (review P2): the kitchen frame is API 29,
        // and ProvisionActivity's pre-34 caller check must never reach an
        // unguarded platform API. InlinedApi stays a warning (Process.ROOT_UID
        // / SHELL_UID are inlined int constants, safe on API 24+).
        checkReleaseBuilds = true
        abortOnError = true
        checkOnly += "NewApi"
        checkOnly += "InlinedApi"
    }

    // Profile builds too: tool/perf_gate.sh installs its scenarios over the
    // display's Dearth, which takes the same key. Releases update themselves
    // in place (SPEC §15.3), so every build a display runs shares one key.
    val releaseSigning = signingConfigs.findByName("release")
    buildTypes {
        release {
            signingConfig = releaseSigning ?: signingConfigs.getByName("debug")
        }
        findByName("profile")?.signingConfig = releaseSigning ?: signingConfigs.getByName("debug")
    }
}

// Fail closed for release/profile work only, at task-graph time: a missing
// keystore must not break `flutter run`/debug builds or Gradle configuration
// for IDE sync and `tasks`. Any release/profile task (assembleRelease,
// bundleRelease, profile scenarios, etc.) still refuses a debug-signed build
// unless the explicit local override is set (CI-4, SEC-14).
val appProjectPath = project.path
gradle.taskGraph.whenReady {
    // Only this app project's variant tasks matter: plugin subprojects can
    // schedule their own preProfileBuild tasks even for a debug build.
    val releaseRequested = allTasks.any { task ->
        task.project.path == appProjectPath &&
            (task.name.contains("release", ignoreCase = true) || task.name.contains("profile", ignoreCase = true))
    }
    if (releaseRequested && !hasReleaseSigning && !allowDebugSigning) {
        throw GradleException(
            "Release signing is required: provide android/key.properties or DEARTH_KEYSTORE_PATH. " +
                "For a debug-signed non-release test build set DEARTH_ALLOW_DEBUG_SIGNING=1 " +
                "(or -Pdearth.allowDebugSigning=true)."
        )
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
