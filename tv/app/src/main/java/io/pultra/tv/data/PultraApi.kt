package io.pultra.tv.data

import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response

fun normalizeServer(value: String): HttpUrl {
    val entered = value.trim().trimEnd('/')
    val address = if ("://" in entered) entered else "http://$entered"
    val url = address.toHttpUrlOrNull()
    require(url != null && url.username.isEmpty() && url.password.isEmpty() &&
        url.encodedPath == "/" && url.query == null && url.fragment == null &&
        entered.none { it.isWhitespace() } && '\\' !in entered
    ) { "Укажите адрес Pultra, например http://192.168.88.17:3000" }
    return url
}

class PultraException(val status: Int, val details: ApiError?) : IOException(
    when {
        details?.code == "APPROVAL_PENDING" -> "Доступ ожидает одобрения"
        details?.code == "USER_DISABLED" -> "Учётная запись отключена"
        details?.reason in listOf("jellyfin_user_required", "jellyfin_auth_required") ->
            "Подключите профиль Jellyfin в настройках Pultra и войдите снова"
        status == 401 -> "Проверьте логин или выполните вход снова"
        status == 404 -> "Видео или раздел не найден"
        status == 503 -> "Интеграция Pultra недоступна"
        status in 400..499 && !details?.error.isNullOrBlank() -> details?.error
        else -> "Сервер Pultra вернул ошибку ($status)"
    },
)

class PultraApi(
    val server: HttpUrl,
    private val token: String? = null,
    private val client: OkHttpClient = httpClient,
) {
    suspend fun checkServer() = get<SetupStatus>("api/auth/setup-status")
    suspend fun login(username: String, password: String) =
        post<LoginInput, LoginResult>("api/auth/login", LoginInput(username, password))
    suspend fun me() = get<PultraUser>("api/auth/me")
    suspend fun library() = get<List<LibraryItem>>("api/media/library")
    suspend fun resume() = get<List<ResumeItem>>("api/media/continue")
    suspend fun home() = get<HomeResponse>("api/media/home")
    suspend fun discover(query: String) = get<List<DiscoverItem>>("api/media/discover/search", mapOf("q" to query))

    suspend fun detail(route: TitleRoute): Detail {
        val prefix = if (route.discover) "api/media/discover/detail" else "api/media/detail"
        val query = if (route.discover && route.kind == "series") mapOf("idType" to "tmdb") else emptyMap()
        return get("${prefix}/${route.kind}/${segment(route.id)}", query)
    }

    suspend fun hls(id: String, audioIndex: Int?, subtitleIndex: Int?): HlsInfo =
        get("api/media/play/${segment(id)}", buildMap {
            put("client", "tv")
            audioIndex?.let { put("audioIndex", it.toString()) }
            subtitleIndex?.let { put("subtitleIndex", it.toString()) }
        })

    suspend fun releases(query: ReleaseQuery) = post<ReleaseQuery, List<Release>>("api/media/release/search", query)
    suspend fun grab(release: ReleaseGrab) {
        execute(request("api/media/release/grab", body = json.encodeToString(release)))
    }

    suspend fun report(event: String, report: PlaybackReport) {
        val response = post<PlaybackReport, ReportResult>("api/media/playback/$event", report)
        check(response.linked) { "Свяжите учётную запись Pultra с Jellyfin" }
    }

    fun directUrl(id: String) = url("api/media/direct/${segment(id)}")

    fun hlsUrl(path: String): HttpUrl {
        val resolved = server.resolve(path)
        require(resolved != null && sameOrigin(resolved) && resolved.username.isEmpty() &&
            resolved.password.isEmpty() && resolved.encodedPath.startsWith("/api/media/jellyfin/")) {
            "Pultra вернул недопустимый адрес видео"
        }
        return resolved
    }

    fun poster(id: String, backdrop: Boolean = false): String = url("api/poster", buildMap {
        put("jf", id)
        if (backdrop) put("type", "Backdrop")
    }).toString()

    fun remotePoster(remote: String?, backdrop: Boolean = false): String? =
        remote?.takeIf { it.isNotBlank() }?.let {
            val source = if (it.startsWith("/")) "https://image.tmdb.org/t/p/${if (backdrop) "w1280" else "w342"}$it" else it
            url("api/poster", mapOf("url" to source, "w" to if (backdrop) "w1280" else "w342")).toString()
        }

    fun mediaClient(): OkHttpClient = httpClient.newBuilder().readTimeout(35, TimeUnit.SECONDS).addInterceptor { chain ->
        val request = chain.request()
        val path = request.url.encodedPath
        if (!sameOrigin(request.url) || !(path.startsWith("/api/media/direct/") || path.startsWith("/api/media/jellyfin/"))) {
            throw IOException("Недопустимый адрес видеопотока")
        }
        chain.proceed(request.newBuilder().apply { token?.let { header("Authorization", "Bearer $it") } }.build())
    }.build()

    private fun sameOrigin(url: HttpUrl) = url.scheme == server.scheme && url.host == server.host && url.port == server.port

    private fun url(path: String, query: Map<String, String> = emptyMap()) =
        checkNotNull(server.resolve(path)).newBuilder().apply {
            query.forEach { (key, value) -> addQueryParameter(key, value) }
        }.build()

    private fun request(path: String, query: Map<String, String> = emptyMap(), body: String? = null) =
        Request.Builder().url(url(path, query)).apply {
            token?.let { header("Authorization", "Bearer $it") }
            body?.let { post(it.toRequestBody("application/json".toMediaType())) }
        }.build()

    private suspend inline fun <reified T> get(path: String, query: Map<String, String> = emptyMap()): T =
        json.decodeFromString(execute(request(path, query)))

    private suspend inline fun <reified I, reified O> post(path: String, input: I): O =
        json.decodeFromString(execute(request(path, body = json.encodeToString(input))))

    private suspend fun execute(request: Request): String = suspendCancellableCoroutine { continuation ->
        val call = client.newCall(request)
        continuation.invokeOnCancellation { call.cancel() }
        call.enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) {
                continuation.resumeWithException(e)
            }

            override fun onResponse(call: Call, response: Response) {
                continuation.resumeWith(runCatching {
                    response.use {
                        val body = it.body?.string().orEmpty()
                        if (!it.isSuccessful) {
                            val details = runCatching { json.decodeFromString<ApiError>(body) }.getOrNull()
                            throw PultraException(it.code, details)
                        }
                        body
                    }
                })
            }
        })
    }

    private fun segment(text: String): String {
        require(text.matches(Regex("[A-Za-z0-9-]+"))) { "Некорректный идентификатор видео" }
        return text
    }

    companion object {
        private val json = Json { ignoreUnknownKeys = true }
        private val httpClient = OkHttpClient.Builder().readTimeout(20, TimeUnit.SECONDS).followRedirects(false).build()
    }
}
