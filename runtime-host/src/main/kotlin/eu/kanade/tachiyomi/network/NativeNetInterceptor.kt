package eu.kanade.tachiyomi.network

import java.io.IOException
import java.util.Locale
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject
import okhttp3.Cookie
import okhttp3.CookieJar
import okhttp3.Headers
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.tachiyomi.NativeNet

/**
 * Bridges OkHttp requests through iOS NativeNet (URLSession / NativeNetworkTransport)
 * when configured on device, keeping TLS, cookies, credentials, and cancellation native.
 */
class NativeNetInterceptor(
    private val cookieJar: CookieJar? = null,
    private val dispatcher: (ByteArray, Buffer?) -> Array<ByteArray>? = { meta, buf ->
        NativeNet.call_utf8(meta, buf)
    }
) : Interceptor {
    private val singleValueHeaders = setOf(
        "user-agent", "content-type", "content-length", "host",
        "authorization", "proxy-authorization", "referer", "origin"
    )

    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val coalesced = LinkedHashMap<String, Pair<String, MutableList<String>>>()
        for (i in 0 until request.headers.size) {
            val rawName = request.headers.name(i)
            val rawValue = request.headers.value(i)
            val lower = rawName.lowercase(Locale.ROOT)
            val entry = coalesced[lower]
            if (entry == null) {
                coalesced[lower] = rawName to mutableListOf(rawValue)
            } else {
                entry.second.add(rawValue)
            }
        }
        val jarCookies = cookieJar?.loadForRequest(request.url).orEmpty()
        if (jarCookies.isNotEmpty()) {
            val cookieHeader = jarCookies.joinToString("; ") { "${it.name}=${it.value}" }
            val existing = coalesced["cookie"]
            if (existing == null) {
                coalesced["cookie"] = "Cookie" to mutableListOf(cookieHeader)
            } else {
                existing.second.add(cookieHeader)
            }
        }

        val meta = buildJsonObject {
            put("url", request.url.toString())
            put("method", request.method)
            putJsonObject("headers") {
                for ((lower, entry) in coalesced) {
                    val (headerName, values) = entry
                    val merged = when {
                        lower == "cookie" -> values.filter { it.isNotEmpty() }.joinToString("; ")
                        lower in singleValueHeaders -> values.last()
                        else -> values.joinToString(", ")
                    }
                    put(headerName, merged)
                }
            }
            put("followRedirects", true)
            put("noCookie", false)
        }.toString().toByteArray(Charsets.UTF_8)

        val requestBuffer: Buffer? = request.body?.let { body ->
            val buf = Buffer()
            body.writeTo(buf)
            buf
        }

        val nativeResult = dispatcher(meta, requestBuffer)
            ?: throw IOException("NativeNet returned null response")
        if (nativeResult.size != 2 || nativeResult[0].isEmpty()) {
            throw IOException("NativeNet returned malformed frame")
        }

        val responseJson = Json.parseToJsonElement(String(nativeResult[0], Charsets.UTF_8)) as? JsonObject
            ?: throw IOException("NativeNet metadata is not an object")
        val code = (responseJson["code"] as? JsonPrimitive)?.intOrNull ?: 500
        val error = (responseJson["error"] as? JsonPrimitive)?.takeIf { it.isString }?.content
        if (error != null && code >= 500 && nativeResult[1].isEmpty()) {
            throw IOException(error)
        }

        val headersBuilder = Headers.Builder()
        val parsedCookies = mutableListOf<Cookie>()
        val rawHeaders = responseJson["headers"] as? JsonObject
        if (rawHeaders != null) {
            for ((k, v) in rawHeaders) {
                val value = (v as? JsonPrimitive)?.content ?: continue
                headersBuilder.addUnsafeNonAscii(k, value)
                if (k.equals("Set-Cookie", ignoreCase = true) && cookieJar != null) {
                    Cookie.parse(request.url, value)?.let { parsedCookies.add(it) }
                }
            }
        }
        val headers = headersBuilder.build()
        if (parsedCookies.isNotEmpty()) {
            cookieJar?.saveFromResponse(request.url, parsedCookies)
        }
        val isChallenge = isCloudflareChallengeResponse(code, headers) {
            val previewBytes = minOf(nativeResult[1].size, 65_536)
            String(nativeResult[1], 0, previewBytes, Charsets.UTF_8)
        }
        if (isChallenge) {
            throw BrowserVerificationRequiredException()
        }

        val contentType = headers["Content-Type"]?.toMediaTypeOrNull()
        val responseBody = nativeResult[1].toResponseBody(contentType)
        val message = (responseJson["message"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: ""
        return Response.Builder()
            .request(request)
            .protocol(Protocol.HTTP_1_1)
            .code(code)
            .message(message)
            .headers(headers)
            .body(responseBody)
            .build()
    }
}
