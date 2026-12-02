package io.pultra.tv

import io.pultra.tv.data.StoredSession
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withTimeout
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class TvViewModelTest {
    @Before
    fun setMain() = Dispatchers.setMain(UnconfinedTestDispatcher())

    @After
    fun resetMain() = Dispatchers.resetMain()

    @Test
    fun signsInLoadsMediaAndKeepsLibrarySearchAvailableWithoutDiscover() = runBlocking {
        MockWebServer().use { server ->
            server.dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse {
                    val (status, body) = when (request.requestUrl?.encodedPath) {
                        "/api/auth/setup-status" -> 200 to """{"setupRequired":false}"""
                        "/api/auth/login" -> 200 to """{"token":"jwt","user":{"username":"viewer"}}"""
                        "/api/auth/me" -> 200 to """{"username":"viewer"}"""
                        "/api/media/library" -> 200 to """[{"id":"id","name":"Тестовый фильм","type":"Movie"}]"""
                        "/api/media/continue" -> 200 to "[]"
                        "/api/media/home" -> 200 to """{"hero":null}"""
                        else -> 503 to """{"configured":false}"""
                    }
                    return MockResponse().setResponseCode(status).setBody(body)
                }
            }
            val store = InMemorySessionStore()
            val model = TvViewModel(store)
            model.login(server.url("/").toString(), "viewer", "pw")
            val loaded = withTimeout(5_000) { model.state.first { it.library.isNotEmpty() } }
            assertEquals("viewer", loaded.session?.username)
            assertEquals("jwt", store.load()?.token)
            model.search("фильм")
            val search = withTimeout(5_000) { model.state.first { it.discoverError != null } }
            assertEquals(listOf("Тестовый фильм"), search.librarySearch().map { it.name })
            model.logout()
            assertNull(store.load())
            assertNull(model.state.value.session)
            assertEquals(server.url("/").toString().removeSuffix("/"), model.state.value.savedServer)
        }
    }

    @Test
    fun expiredStoredTokenShowsLoginAndRetainsServerAddress() = runBlocking {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setResponseCode(401).setBody("""{"error":"invalid or expired token"}"""))
            val address = server.url("/").toString()
            val store = InMemorySessionStore()
            store.save(StoredSession(address, "expired", "viewer"))
            val model = TvViewModel(store)
            val login = withTimeout(5_000) { model.state.first { it.loginMessage != null } }
            assertNull(login.session)
            assertNull(store.load())
            assertEquals(address, login.savedServer)
            assertEquals("Сеанс истёк. Войдите снова.", login.loginMessage)
        }
    }

    private class InMemorySessionStore : SessionStore {
        private var savedSession: StoredSession? = null
        private var savedServer = ""
        override fun load() = savedSession
        override fun server() = savedServer
        override fun save(session: StoredSession) {
            savedServer = session.server
            savedSession = session
        }
        override fun clear() { savedSession = null }
    }
}
