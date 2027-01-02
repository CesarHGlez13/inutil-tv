package dev.cesar.tubotv

import android.content.Context
import android.os.Build
import android.system.Os
import io.flutter.FlutterInjector
import java.io.File
import java.io.FileInputStream
import java.io.InputStream

/**
 * Localizador centralizado de núcleos nativos (`.so`) y assets auxiliares
 * (BIOS / drivers Mesa Turnip) descargados bajo demanda en `filesDir/inutix_cores/`.
 *
 * Permite mantener el APK unificado liviano (~25 MB) sin emuladores embebidos,
 * cargando tanto cores Libretro (`dlopen`) como motores standalone (`System.load`:
 * `libhakuxcore.so`, `libe.so`, `libyuzu-android.so`) desde almacenamiento privado
 * con permisos `0555` compatibles con Android 14–16 (`targetSdk 35`).
 */
object InutixCoreLocator {
    private val safeCoreRegex = Regex("^[A-Za-z0-9._-]+\\.so$")
    private val safeAbis = setOf("arm64-v8a", "armeabi-v7a", "x86_64", "x86")

    fun coresRoot(context: Context): File =
        File(context.filesDir, "inutix_cores").apply { mkdirs() }

    fun assetsRoot(context: Context): File =
        File(coresRoot(context), "assets").apply { mkdirs() }

    fun supportedAbis(): List<String> =
        Build.SUPPORTED_ABIS?.filter { !it.isNullOrBlank() }?.toList()
            ?: listOf("armeabi-v7a")

    fun isSafeCoreFileName(fileName: String): Boolean {
        if (fileName.isBlank() || !fileName.endsWith(".so")) return false
        if (fileName.contains("/") || fileName.contains("\\") || fileName.contains("..")) {
            return false
        }
        return safeCoreRegex.matches(fileName)
    }

    fun isSafeAbi(abi: String): Boolean = abi in safeAbis

    fun applyReadOnlyExec(file: File) {
        // Android 14+ (targetSdk 35): los .so cargados desde filesDir no deben
        // tener permiso de escritura (0555 octal = 365 decimal = r-xr-xr-x).
        val chmodOk = runCatching {
            Os.chmod(file.absolutePath, 365)
            true
        }.getOrDefault(false)
        if (!chmodOk) {
            runCatching { file.setReadable(true, false) }
            runCatching { file.setExecutable(true, false) }
            runCatching { file.setWritable(false, false) }
        }
    }

    fun isZipFile(file: File): Boolean {
        if (!file.isFile || file.length() < 4L) return false
        return runCatching {
            FileInputStream(file).use { ins ->
                val magic = ByteArray(4)
                ins.read(magic) == 4 &&
                    magic[0] == 0x50.toByte() &&
                    magic[1] == 0x4B.toByte() &&
                    magic[2] == 0x03.toByte() &&
                    magic[3] == 0x04.toByte()
            }
        }.getOrDefault(false)
    }

    /**
     * Resuelve un archivo `.so` priorizando `nativeLibraryDir` (si está incluido en el APK)
     * y luego `filesDir/inutix_cores/<abi>/<libName>` según `Build.SUPPORTED_ABIS`.
     */
    fun resolveCoreFile(context: Context, libName: String): File? {
        if (!isSafeCoreFileName(libName)) return null
        val nativeDir = context.applicationInfo.nativeLibraryDir
        if (!nativeDir.isNullOrEmpty()) {
            val bundled = File(nativeDir, libName)
            if (bundled.isFile && bundled.length() > 0L && bundled.canRead()) {
                return bundled
            }
        }
        val root = File(context.filesDir, "inutix_cores")
        if (!root.exists()) return null
        for (abi in supportedAbis()) {
            val downloaded = File(File(root, abi), libName)
            if (downloaded.isFile && downloaded.length() > 0L && downloaded.canRead()) {
                applyReadOnlyExec(downloaded)
                return downloaded
            }
        }
        return null
    }

    fun isBundledInNativeDir(context: Context, file: File): Boolean {
        val nativeDir = context.applicationInfo.nativeLibraryDir ?: return false
        return runCatching {
            file.canonicalPath.startsWith(File(nativeDir).canonicalPath)
        }.getOrDefault(false)
    }

    /**
     * Abre un asset descargado previamente en `filesDir/inutix_cores/assets/<relativePath>`
     * (p. ej. `bios/scph30001r.bin` o `xendroid/turnip_aio.zip`) o, como respaldo,
     * desde los assets empaquetados del APK.
     */
    fun openBundledOrDownloadedAsset(
        context: Context,
        relativePath: String,
    ): InputStream? {
        val clean = relativePath.trimStart('/').removePrefix("assets/")
        if (clean.contains("..")) return null

        val downloaded = File(File(context.filesDir, "inutix_cores/assets"), clean)
        if (downloaded.isFile && downloaded.length() > 0L && downloaded.canRead()) {
            return runCatching { FileInputStream(downloaded) }.getOrNull()
        }

        // Respaldo: assets del APK (Flutter assets o Android assets directos).
        val flutterKey = runCatching {
            FlutterInjector.instance().flutterLoader().getLookupKeyForAsset("assets/$clean")
        }.getOrNull()
        val candidates = listOfNotNull(
            flutterKey,
            "flutter_assets/assets/$clean",
            clean,
            "assets/$clean",
        ).distinct()
        for (cand in candidates) {
            val stream = runCatching { context.assets.open(cand) }.getOrNull()
            if (stream != null) return stream
        }
        return null
    }

    /**
     * Detecta si el equipo tiene GPU Adreno y qué paquete Turnip necesita:
     * `"turnip_a8xx"`, `"turnip_aio"`, o `"none"` si no es Adreno.
     */
    fun detectTurnipVariant(): String {
        val kgsl = File("/dev/kgsl-3d0")
        if (!kgsl.exists()) return "none"
        val gpuModel = runCatching {
            File("/sys/class/kgsl/kgsl-3d0/gpu_model")
                .takeIf { it.exists() }
                ?.readText()
                ?.trim()
                .orEmpty()
        }.getOrDefault("")
        val soc = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            Build.SOC_MODEL.orEmpty()
        } else {
            ""
        }
        val combined = "$gpuModel $soc ${Build.HARDWARE} ${Build.BOARD}".lowercase()
        val isAdreno8xx = combined.contains("adreno8") ||
            combined.contains("adreno (tm) 8") ||
            combined.contains("adreno 8") ||
            combined.contains("sm8750") ||
            combined.contains("sm8850") ||
            combined.contains("pakala") ||
            combined.contains("canoe")
        return if (isAdreno8xx) "turnip_a8xx" else "turnip_aio"
    }

    fun hasTurnipAsset(context: Context, variant: String): Boolean {
        if (variant == "none" || variant.isBlank()) return true
        val rel = "xendroid/$variant.zip"
        val downloaded = File(File(context.filesDir, "inutix_cores/assets"), rel)
        if (downloaded.isFile && downloaded.length() > 500_000L) return true
        // También puede ya estar extraído en dataDir/inutix_x360_driver
        val drvRoot = File(context.applicationInfo.dataDir, "inutix_x360_driver")
        val extracted = drvRoot.listFiles()?.any { dir ->
            dir.isDirectory &&
                dir.name.startsWith(variant) &&
                File(dir, "libvulkan_freedreno.so").let { it.isFile && it.length() > 1_000_000L }
        } == true
        if (extracted) return true
        return runCatching {
            context.assets.open(rel).use { true }
        }.getOrDefault(false)
    }
}
