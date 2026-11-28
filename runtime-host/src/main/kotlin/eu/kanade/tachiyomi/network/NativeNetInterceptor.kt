package eu.kanade.tachiyomi.network

import java.io.IOException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject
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
internal class NativeNetInterceptor : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val meta = buildJsonObject {
            put("url", request.url.toString())
            put("method", request.method)
            putJsonObject("headers") {
                for (i in 0 until request.headers.size) {
                    put(request.headers.name(i), request.headers.value(i))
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

        val nativeResult = NativeNet.call_utf8(meta, requestBuffer)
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
        val rawHeaders = responseJson["headers"] as? JsonObject
        if (rawHeaders != null) {
            for ((k, v) in rawHeaders) {
                val value = (v as? JsonPrimitive)?.content ?: continue
                headersBuilder.addUnsafeNonAscii(k, value)
            }
        }
        val headers = headersBuilder.build()
        if (headers["cf-mitigated"].equals("challenge", ignoreCase = true) ||
            (code == 403 && headers["server"]?.contains("cloudflare", ignoreCase = true) == true)
        ) {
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
