plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "dev.cesar.tubotv"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        prefab = true
        buildConfig = true
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.cesar.tubotv"
        // media_kit requiere API 21+; Flutter 3.50 fija el piso efectivo en API 24 (Android 7.0).
        // Piso real = 24 (flutter.minSdkVersion manda sobre el maxOf). Se deja
        // explícito por claridad: `addExcludedRoute` es API 22 y el servicio ya
        // lo llama DIRECTAMENTE (R8 poda los métodos que solo se buscan por
        // reflexión, ver TunnelVpnService.kt).
        minSdk = maxOf(22, flutter.minSdkVersion)
        // Fijado en API 35 (Android 15 estable): compileSdk 36 compila plugins recientes
        // sin disparar rechazos de PackageInstaller OEM en Android 11-15.
        targetSdk = 35
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        buildConfigField("boolean", "TV_LIGHT", "false")

        externalNativeBuild {
            cmake {
                arguments("-DANDROID_STL=c++_shared")
            }
        }
    }

    // APK unificado liviano (~25 MB): ningún emulador va embebido en el APK.
    // `src/main/jniLibs` permanece intacto en disco para empaquetado de servidor
    // y pruebas; `src/main/jniLibs-minimal` solo enlaza los 8 hooks ligeros (<500 KB)
    // de Vulkan/Adreno en arm64-v8a. Todos los emuladores (18 Libretro + Xbox/X360/Switch),
    // BIOS y drivers Turnip se descargan bajo demanda a `filesDir/inutix_cores/`.
    sourceSets {
        getByName("main") {
            jniLibs.setSrcDirs(listOf("src/main/jniLibs-minimal"))
        }
    }

    signingConfigs {
        create("release") {
            // Clave propia de Inútil TV (guardar copia de seguridad del .keystore)
            storeFile = file("tubotv-release.keystore")
            storePassword = "tubotv2026"
            keyAlias = "tubotv"
            keyPassword = "tubotv2026"
            // Firmar con v1 + v2 + v3 simultáneamente para máxima compatibilidad
            // con Android 7-16, Android TV Boxes y gestores/instaladores OEM.
            enableV1Signing = true
            enableV2Signing = true
            enableV3Signing = true
        }
    }

    packaging {
        jniLibs {
            // Extraer .so al instalar evita fallos de alineación 16 KB en dispositivos
            // Android 15/16 con páginas de 16 KB y reduce el tamaño del APK.
            useLegacyPackaging = true
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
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
    // Motor Chromium HTTP/3 (QUIC sobre UDP 443) para TunnelVpnService: permite
    // evadir proxies corporativos TCP que bloquean o interceptan HTTPS/WSS.
    implementation("org.chromium.net:cronet-embedded:143.7445.0")
    // Atestación Play Integrity (Fase 2.4) con degradación elegante en cajas TV sin GMS.
    implementation("com.google.android.play:integrity:1.4.0")
    // Motor de audio profesional de baja latencia de Google (AAudio MMAP + fallback OpenSL ES).
    implementation("com.google.oboe:oboe:1.9.3")
    // Chrome Custom Tabs nativo para forzar com.android.chrome en Checkout Pro (Mercado Pago).
    implementation("androidx.browser:browser:1.8.0")
}
