package xendroid.emulator

import androidx.annotation.Keep
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors

@Keep
class HttpResponse(
    @JvmField val statusCode: Int,
    @JvmField val body: ByteArray,
    @JvmField val error: String?,
)

@Keep
object XLiveHttpBridge {
    private const val USER_AGENT = "xenia"
    private val pool = Executors.newCachedThreadPool()

    @JvmStatic
    fun cancelAll() {
        // Best-effort no-op for HttpURLConnection-backed requests.
    }

    private fun normalizeUrl(url: String): String {
        val trimmed = url.trim()
        return if (
            trimmed.startsWith("http://", ignoreCase = true) ||
            trimmed.startsWith("https://", ignoreCase = true)
        ) {
            trimmed
        } else {
            "http://$trimmed"
        }
    }

    private fun execute(
        url: String,
        method: String,
        timeoutSec: Int,
        contentType: String? = null,
        accept: String = "application/json, application/octet-stream, */*",
        body: ByteArray? = null,
    ): HttpResponse {
        var conn: HttpURLConnection? = null
        return try {
            val timeoutMs = (if (timeoutSec > 0) timeoutSec else 15) * 1000
            conn = (URL(normalizeUrl(url)).openConnection() as HttpURLConnection).apply {
                requestMethod = method
                connectTimeout = minOf(timeoutMs, 10_000)
                readTimeout = timeoutMs
                setRequestProperty("User-Agent", USER_AGENT)
                setRequestProperty("Accept", accept)
                if (contentType != null) {
                    setRequestProperty("Content-Type", contentType)
                }
                if (body != null) {
                    doOutput = true
                    setFixedLengthStreamingMode(body.size)
                }
            }
            if (body != null) {
                conn.outputStream.use { it.write(body) }
            }
            val code = conn.responseCode
            val stream = if (code in 200..399) conn.inputStream else conn.errorStream
            val bytes = if (stream != null) {
                BufferedInputStream(stream).use { input ->
                    val out = ByteArrayOutputStream()
                    val buf = ByteArray(8192)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                    }
                    out.toByteArray()
                }
            } else {
                ByteArray(0)
            }
            HttpResponse(code, bytes, null)
        } catch (t: Throwable) {
            HttpResponse(0, ByteArray(0), t.message ?: t.javaClass.simpleName)
        } finally {
            runCatching { conn?.disconnect() }
        }
    }

    @JvmStatic
    fun get(url: String, timeoutSec: Int): HttpResponse =
        execute(url, "GET", timeoutSec)

    @JvmStatic
    fun postJson(url: String, jsonBody: String): HttpResponse =
        execute(
            url = url,
            method = "POST",
            timeoutSec = 15,
            contentType = "application/json; charset=utf-8",
            accept = "application/json",
            body = jsonBody.toByteArray(Charsets.UTF_8),
        )

    @JvmStatic
    fun postBinary(url: String, data: ByteArray): HttpResponse =
        execute(
            url = url,
            method = "POST",
            timeoutSec = 15,
            contentType = "application/x-www-form-urlencoded",
            accept = "*/*",
            body = data,
        )

    @JvmStatic
    fun delete(url: String): HttpResponse =
        execute(
            url = url,
            method = "DELETE",
            timeoutSec = 8,
            contentType = "application/json",
            accept = "application/json",
        )

    @JvmStatic
    fun heartbeat(url: String): Boolean {
        val resp = execute(url, "HEAD", 8)
        return resp.statusCode in 200..399
    }

    @JvmStatic
    fun getMulti(urls: Array<String>, timeoutSec: Int): Array<HttpResponse> {
        if (urls.isEmpty()) return emptyArray()
        val results = Array(urls.size) { HttpResponse(0, ByteArray(0), "Not executed") }
        val latch = CountDownLatch(urls.size)
        for (i in urls.indices) {
            pool.execute {
                try {
                    results[i] = execute(
                        url = urls[i],
                        method = "GET",
                        timeoutSec = timeoutSec,
                        accept = "application/octet-stream, */*",
                    )
                } finally {
                    latch.countDown()
                }
            }
        }
        latch.await()
        return results
    }
}
