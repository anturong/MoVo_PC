import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 正式签名（1.29.3 起固定）：从 android/key.properties 读 storeFile/密码/alias。
// key.properties 与 jks 一律不进 git（android/.gitignore 已忽略），备份在
// OneDrive「我编写的常用工具\MoVo\keystore\」，规程见仓库 BUILD_REPRODUCE.md。
// 文件缺失时回落 debug 签名并警告——本机构建不挂，但产物只能用于调试。
val keystoreProps = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}
val hasReleaseKeystore = keystoreProps.getProperty("storeFile") != null

android {
    namespace = "com.movo.input"
    compileSdk = 36
    // 固定为本机已安装的 NDK（AGP 8.7 默认要 27.0.12077973，但 SDK Manager
    // 走代理下载该包会截断损坏，装不上；App 无自有 C++ 代码，用 26.3 即可）
    ndkVersion = "26.3.11579264"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.movo.input"
        minSdk = 26
        targetSdk = 35
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    if (hasReleaseKeystore) {
        signingConfigs {
            create("release") {
                storeFile = file(keystoreProps.getProperty("storeFile"))
                storePassword = keystoreProps.getProperty("storePassword")
                keyAlias = keystoreProps.getProperty("keyAlias")
                keyPassword = keystoreProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                // 兜底不挂构建，但必须让人看见：这个产物不能发布。
                logger.warn("⚠️ key.properties 缺失，release 回落 debug 签名（仅供调试，严禁发布）")
                signingConfigs.getByName("debug")
            }
        }
    }
}

flutter {
    source = "../.."
}
