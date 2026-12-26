plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing inputs, supplied at build time. Never commit them. Each input is a Gradle
// property (-P) or an environment variable. Prefer the environment for passwords: it keeps
// them out of the process arguments.
//   merescan.keystoreFile      or MERESCAN_KEYSTORE_FILE      path to the upload keystore
//   merescan.keystorePassword  or MERESCAN_KEYSTORE_PASSWORD  keystore password
//   merescan.keyAlias          or MERESCAN_KEY_ALIAS          key alias
//   merescan.keyPassword       or MERESCAN_KEY_PASSWORD       key password
// -Pmerescan.ciUnsigned=true builds a release without signing (CI compile check only).
val signingPropertyNames = listOf(
    "merescan.keystoreFile",
    "merescan.keystorePassword",
    "merescan.keyAlias",
    "merescan.keyPassword",
)
fun signingProperty(name: String): String? {
    val envName = "MERESCAN_" + name.removePrefix("merescan.").replace(Regex("([A-Z])"), "_$1").uppercase()
    return (providers.gradleProperty(name).orNull ?: providers.environmentVariable(envName).orNull)
        ?.takeIf { it.isNotBlank() }
}

val ciUnsigned = providers.gradleProperty("merescan.ciUnsigned").orNull == "true"
val missingSigningProperties = signingPropertyNames.filter { signingProperty(it) == null }

android {
    namespace = "dev.seilbekskindirov.merescan"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "dev.seilbekskindirov.merescan"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (missingSigningProperties.isEmpty()) {
            create("release") {
                storeFile = file(signingProperty("merescan.keystoreFile")!!)
                storePassword = signingProperty("merescan.keystorePassword")
                keyAlias = signingProperty("merescan.keyAlias")
                keyPassword = signingProperty("merescan.keyPassword")
            }
        }
    }

    buildTypes {
        release {
            if (!ciUnsigned && missingSigningProperties.isEmpty()) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }
}

// Fail a release build that has no signing inputs. Debug builds are not affected.
gradle.taskGraph.whenReady {
    val releaseRequested = allTasks.any { it.project == project && it.name.contains("Release") }
    if (releaseRequested && !ciUnsigned && missingSigningProperties.isNotEmpty()) {
        throw GradleException(
            "Release signing inputs are missing: ${missingSigningProperties.joinToString()}. " +
                "Pass them with -P or MERESCAN_* environment variables, or pass " +
                "-Pmerescan.ciUnsigned=true for an unsigned CI build.",
        )
    }
}

flutter {
    source = "../.."
}
