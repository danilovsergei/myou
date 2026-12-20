import java.io.File
import java.io.FileInputStream
import java.util.Properties
import org.gradle.api.GradleException

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

fun signingValue(envKey: String, propKey: String): String? {
    val envVal = System.getenv(envKey)?.trim()
    if (!envVal.isNullOrEmpty()) return envVal
    val propVal = keystoreProperties.getProperty(propKey)?.trim()
    return if (!propVal.isNullOrEmpty()) propVal else null
}

val releaseStoreFile = signingValue("ANDROID_KEYSTORE_PATH", "storeFile")
val releaseStorePassword = signingValue("ANDROID_KEYSTORE_PASSWORD", "storePassword")
val releaseKeyAlias = signingValue("ANDROID_KEY_ALIAS", "keyAlias")
val releaseKeyPassword = signingValue("ANDROID_KEY_PASSWORD", "keyPassword")

val releaseSigningValues = listOf(
    releaseStoreFile,
    releaseStorePassword,
    releaseKeyAlias,
    releaseKeyPassword,
)
val hasAnyReleaseSigning = releaseSigningValues.any { it != null }
val hasAllReleaseSigning = releaseSigningValues.all { it != null }

if (hasAnyReleaseSigning && !hasAllReleaseSigning) {
    throw GradleException(
        "Incomplete release signing configuration. Provide all four values " +
            "(ANDROID_KEYSTORE_PATH/storeFile, ANDROID_KEYSTORE_PASSWORD/storePassword, " +
            "ANDROID_KEY_ALIAS/keyAlias, ANDROID_KEY_PASSWORD/keyPassword)."
    )
}

val resolvedReleaseStoreFile: File? = if (hasAllReleaseSigning) {
    val rawPath = releaseStoreFile!!
    val file = if (rawPath.startsWith("~/")) {
        File(System.getProperty("user.home"), rawPath.removePrefix("~/"))
    } else {
        rootProject.file(rawPath)
    }
    if (!file.exists()) {
        throw GradleException("Release keystore file not found: ${file.absolutePath}")
    }
    file
} else {
    null
}

android {
    namespace = "io.github.danilovsergei.myou"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "io.github.danilovsergei.myou"
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        val targetPlatform = project.findProperty("target-platform") as? String
        if (targetPlatform == "android-arm64") {
            ndk {
                abiFilters.clear()
                abiFilters.add("arm64-v8a")
            }
        } else if (targetPlatform == "android-arm") {
            ndk {
                abiFilters.clear()
                abiFilters.add("armeabi-v7a")
            }
        } else if (targetPlatform == "android-x64") {
            ndk {
                abiFilters.clear()
                abiFilters.add("x86_64")
            }
        }
    }

    signingConfigs {
        if (hasAllReleaseSigning) {
            create("release") {
                storeFile = resolvedReleaseStoreFile
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasAllReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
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

dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
}
