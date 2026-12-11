// 빌드 스크립트 안에서 `java`는 Gradle의 java 설정을 가리키므로 java.util의 클래스(Properties, Base64)는 import로 가져온다.
import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    // START: FlutterFire Configuration
    id("com.google.gms.google-services")
    id("com.google.firebase.crashlytics")
    // END: FlutterFire Configuration
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// android/key.properties (git 제외). 예시는 key.properties.example
val keystoreProperties =
    Properties().apply {
        val file = rootProject.file("key.properties")
        // UTF-8로 읽는다. 기본(ISO-8859-1)으로 읽으면 경로의 한글(예: D:/02_개인/...)이 깨진다.
        if (file.exists()) file.reader(Charsets.UTF_8).use { load(it) }
    }

// --dart-define / --dart-define-from-file 값. Flutter가 "키=값"을 base64로 바꿔 쉼표로 이어 넘긴다.
val dartDefines: Map<String, String> =
    (project.findProperty("dart-defines") as String?)
        ?.split(",")
        ?.mapNotNull { encoded ->
            runCatching { String(Base64.getDecoder().decode(encoded), Charsets.UTF_8) }.getOrNull()
        }?.mapNotNull { entry ->
            entry.split("=", limit = 2).takeIf { it.size == 2 }?.let { it[0] to it[1] }
        }?.toMap()
        ?: emptyMap()

// AdMob 앱 ID (docs/RELEASE.md 8장). 비밀값이 아니지만 광고 단위 ID와 한곳(dart_defines.release.json)에서 관리한다.
// 없으면 Google 테스트 앱 ID: 개발 빌드는 테스트 광고만 나온다.
val admobTestAppId = "ca-app-pub-3940256099942544~3347511713"
val admobAppId = dartDefines["ADMOB_APP_ID"]?.trim()?.takeIf { it.isNotEmpty() } ?: admobTestAppId
// 형식이 틀린 앱 ID(예: 예시 파일의 <...>를 그대로 둠)로 빌드하면 AdMob SDK가 앱을 켜자마자 멈춘다. 빌드에서 막는다.
require(Regex("ca-app-pub-\\d+~\\d+").matches(admobAppId)) {
    "ADMOB_APP_ID 형식이 틀렸습니다: '$admobAppId' (ca-app-pub-숫자~숫자). dart_defines.release.json을 확인하세요."
}
// 광고 단위 ID도 넣었다면 형식을 확인한다 (틀리면 광고가 조용히 안 나온다). 비우면 앱이 테스트 광고 단위를 쓴다.
for (key in listOf("ADMOB_BANNER_ID", "ADMOB_NATIVE_ID", "ADMOB_INTERSTITIAL_ID")) {
    val unit = dartDefines[key]?.trim()?.takeIf { it.isNotEmpty() } ?: continue
    require(Regex("ca-app-pub-\\d+/\\d+").matches(unit)) {
        "$key 형식이 틀렸습니다: '$unit' (ca-app-pub-숫자/숫자). dart_defines.release.json을 확인하세요."
    }
}

android {
    namespace = "kr.naturetec.dinnerdecision"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "kr.naturetec.dinnerdecision"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 26 // Android 8.0 (PLAN.md 1.3)
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["admobAppId"] = admobAppId
    }

    // 출시용 서명 (6-4). 키와 비밀번호는 android/key.properties에 두고 git에 올리지 않는다.
    // 파일이 없으면 디버그 키로 서명한다 (`flutter run --release`로 시험할 때).
    signingConfigs {
        if (keystoreProperties.isNotEmpty()) {
            create("release") {
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig =
                if (keystoreProperties.isNotEmpty()) {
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

// 출시 빌드인데 AdMob 앱 ID가 테스트 값이면 알린다 (테스트 광고만 나와 수익이 없음).
gradle.taskGraph.whenReady {
    val releasing = allTasks.any { it.project == project && it.name.contains("Release") }
    if (releasing && admobAppId == admobTestAppId) {
        logger.warn("⚠️ ADMOB_APP_ID가 없어 AdMob 테스트 앱 ID로 빌드합니다. 스토어에 올릴 빌드라면 dart_defines.release.json을 확인하세요.")
    }
}
