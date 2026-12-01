package io.pultra.tv

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import io.pultra.tv.data.Detail
import io.pultra.tv.data.DiscoverItem
import io.pultra.tv.data.HomeHero
import io.pultra.tv.data.LibraryItem
import io.pultra.tv.data.PultraApi
import io.pultra.tv.data.PultraException
import io.pultra.tv.data.ResumeItem
import io.pultra.tv.data.StoredSession
import io.pultra.tv.data.WatchQueue
import io.pultra.tv.data.normalizeServer
import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.supervisorScope
import kotlinx.serialization.SerializationException

internal interface SessionStore {
    fun load(): StoredSession?
    fun server(): String
    fun save(session: StoredSession)
    fun clear()
}

internal class PreferencesStore(context: Context) : SessionStore {
    private val prefs = context.getSharedPreferences("pultra", Context.MODE_PRIVATE)
    override fun server() = prefs.getString("server", "").orEmpty()
    override fun load(): StoredSession? {
        val token = prefs.getString("token", null) ?: return null
        return StoredSession(server(), token, prefs.getString("username", "").orEmpty())
    }
    override fun save(session: StoredSession) {
        prefs.edit().putString("server", session.server).putString("token", session.token)
            .putString("username", session.username).apply()
    }
    override fun clear() {
        prefs.edit().remove("token").remove("username").apply()
    }
}

internal data class TvState(
    val savedServer: String = "",
    val session: StoredSession? = null,
    val busy: Boolean = false,
    val loginMessage: String? = null,
    val loading: Boolean = false,
    val libraryError: String? = null,
    val jellyfinWarning: String? = null,
    val playbackWarning: String? = null,
    val library: List<LibraryItem> = emptyList(),
    val resume: List<ResumeItem> = emptyList(),
    val hero: HomeHero? = null,
    val searchQuery: String = "",
    val discoverItems: List<DiscoverItem> = emptyList(),
    val discoverLoading: Boolean = false,
    val discoverError: String? = null,
    val watchQueue: WatchQueue? = null,
) {
    fun librarySearch() = if (searchQuery.isBlank()) emptyList() else
        library.filter { it.name.contains(searchQuery.trim(), ignoreCase = true) }
}

internal class TvViewModel(
    private val store: SessionStore,
    private val makeApi: (String, String?) -> PultraApi = { server, token -> PultraApi(normalizeServer(server), token) },
) : ViewModel() {
    private val mutableState = MutableStateFlow(TvState(savedServer = store.server(), session = store.load()))
    val state = mutableState.asStateFlow()
    private var loadJob: Job? = null
    private var searchJob: Job? = null

    init {
        if (state.value.session != null) refresh()
    }

    fun api(session: StoredSession) = makeApi(session.server, session.token)

    fun checkServer(server: String) = connect {
        val result = makeApi(server, null).checkServer()
        mutableState.update { it.copy(loginMessage = if (result.setupRequired) setupMessage else "Сервер Pultra доступен") }
    }

    fun login(server: String, username: String, password: String) = connect {
        val normalized = normalizeServer(server).toString().removeSuffix("/")
        val api = makeApi(normalized, null)
        check(!api.checkServer().setupRequired) { setupMessage }
        val result = api.login(username.trim(), password)
        val session = StoredSession(normalized, result.token, result.user.username)
        store.save(session)
        mutableState.update { it.copy(session = session, savedServer = normalized, loginMessage = null) }
        refresh()
    }

    fun logout() {
        loadJob?.cancel()
        searchJob?.cancel()
        store.clear()
        mutableState.value = TvState(savedServer = store.server())
    }

    fun refresh() {
        val session = state.value.session ?: return
        loadJob?.cancel()
        loadJob = viewModelScope.launch {
            mutableState.update { it.copy(loading = true, libraryError = null) }
            val api = api(session)
            try {
                api.me()
                supervisorScope {
                    val library = async { attempt { api.library() } }
                    val resume = async { attempt { api.resume() } }
                    val hero = async { attempt { api.home().hero } }
                    val libraryResult = library.await()
                    val resumeResult = resume.await()
                    val heroResult = hero.await()
                    if (listOf(libraryResult, resumeResult, heroResult).any {
                            (it.exceptionOrNull() as? PultraException)?.status == 401
                        }) {
                        expireSession()
                        return@supervisorScope
                    }
                    mutableState.update {
                        it.copy(
                            library = libraryResult.getOrDefault(it.library),
                            resume = resumeResult.getOrDefault(it.resume),
                            hero = heroResult.getOrDefault(it.hero),
                            libraryError = libraryResult.exceptionOrNull()?.tvMessage(),
                        )
                    }
                }
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                if (e is PultraException && e.status == 401) expireSession()
                else mutableState.update { it.copy(libraryError = e.tvMessage()) }
            } finally {
                mutableState.update { it.copy(loading = false) }
            }
        }
    }

    fun search(query: String) {
        searchJob?.cancel()
        mutableState.update {
            it.copy(searchQuery = query, discoverItems = emptyList(), discoverError = null, discoverLoading = false)
        }
        val session = state.value.session ?: return
        if (query.isBlank()) return
        searchJob = viewModelScope.launch {
            mutableState.update { it.copy(discoverLoading = true) }
            val result = attempt { api(session).discover(query.trim()) }
            if ((result.exceptionOrNull() as? PultraException)?.status == 401) {
                expireSession()
                return@launch
            }
            mutableState.update {
                it.copy(
                    discoverLoading = false,
                    discoverItems = result.getOrDefault(emptyList()),
                    discoverError = result.exceptionOrNull()?.tvMessage(),
                )
            }
        }
    }

    fun watch(queue: WatchQueue) {
        mutableState.update { it.copy(watchQueue = queue, playbackWarning = null) }
    }

    fun finishPlayback(sync: Deferred<Unit>) {
        val finished = state.value.watchQueue
        viewModelScope.launch {
            sync.await()
            if (state.value.watchQueue === finished) {
                mutableState.update { it.copy(watchQueue = null) }
                refresh()
            }
        }
    }

    fun progressError(error: String?) {
        mutableState.update { it.copy(playbackWarning = error) }
    }

    fun checkPlaybackProfile(apiError: Throwable) {
        if ((apiError as? PultraException)?.details?.reason?.startsWith("jellyfin_") == true) {
            mutableState.update { it.copy(jellyfinWarning = apiError.tvMessage()) }
        }
    }

    private fun expireSession() {
        logout()
        mutableState.update { it.copy(loginMessage = "Сеанс истёк. Войдите снова.") }
    }

    private fun connect(action: suspend () -> Unit) {
        if (state.value.busy) return
        mutableState.update { it.copy(busy = true, loginMessage = null) }
        viewModelScope.launch {
            val result = attempt(action)
            mutableState.update { it.copy(busy = false, loginMessage = result.exceptionOrNull()?.tvMessage() ?: it.loginMessage) }
        }
    }

    companion object {
        private const val setupMessage = "Сначала настройте администратора в веб-версии Pultra"
    }
}

internal suspend fun <T> attempt(task: suspend () -> T): Result<T> = try {
    Result.success(task())
} catch (error: CancellationException) {
    throw error
} catch (error: Exception) {
    Result.failure(error)
}

internal fun Throwable.tvMessage(): String = when (this) {
    is SerializationException -> "Ответ сервера не соответствует версии Pultra TV"
    is PultraException, is IllegalArgumentException, is IllegalStateException -> message ?: "Ошибка Pultra"
    is IOException -> "Связь с сервером прервана. Проверьте адрес и сеть."
    else -> "Не удалось выполнить действие"
}
