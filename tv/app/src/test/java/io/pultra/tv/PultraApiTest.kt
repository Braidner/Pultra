package io.pultra.tv

import io.pultra.tv.data.PlaybackReport
import io.pultra.tv.data.PultraApi
import io.pultra.tv.data.PultraException
import io.pultra.tv.data.TitleRoute
import io.pultra.tv.data.normalizeServer
import java.io.IOException
import kotlinx.coroutines.runBlocking
import okhttp3.Request
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class PultraApiTest {
    @Test
    fun normalizesLanAndHttpsOrigins() {
        assertEquals("http://192.168.88.17:3000/", normalizeServer(" 192.168.88.17:3000// ").toString())
        assertEquals("https://tv.example.org/", normalizeServer("HTTPS://TV.EXAMPLE.ORG/").toString())
        assertEquals("http://[::1]:3000/", normalizeServer("http://[::1]:3000").toString())
        listOf("", "ftp://example.com", "https://example.com/pultra", "http://a:b@example.com",
            "https://example.com/?q=foo", "https://example.com/#foo", "http:// /foo", "http://host\\evil"
        ).forEach { assertThrows(IllegalArgumentException::class.java) { normalizeServer(it) } }
    }

    @Test
    fun loginPostsCredentialsAndAuthorizedRoutesParseLibraryAndResume() = runBlocking {
        MockWebServer().use { stub ->
            stub.enqueue(response("""{"setupRequired":false}"""))
            stub.enqueue(response("""{"token":"pultra-jwt","user":{"username":"viewer","jellyfinAuthStatus":"token_ok","role":"media"}}"""))
            stub.enqueue(response("""[{"id":"abc","name":"Фильм","type":"Movie","year":null,"addedAt":"2026-07-16T10:00:00Z"}]"""))
            stub.enqueue(response("""[{"id":"ep","title":"Шоу — Серия","kind":"episode","seriesId":"show","positionPct":12,"positionSeconds":128.25}]"""))
            val anonymous = PultraApi(stub.url("/"))
            assertFalse(anonymous.checkServer().setupRequired)
            assertEquals("/api/auth/setup-status", stub.takeRequest().path)
            val login = anonymous.login("viewer", "a password")
            assertEquals("viewer", login.user.username)
            val loginRequest = stub.takeRequest()
            assertEquals("POST", loginRequest.method)
            assertEquals("/api/auth/login", loginRequest.path)
            assertNull(loginRequest.getHeader("Authorization"))
            assertEquals("""{"username":"viewer","password":"a password"}""", loginRequest.body.readUtf8())

            val authenticated = PultraApi(stub.url("/"), login.token)
            assertEquals("2026-07-16T10:00:00Z", authenticated.library().single().addedAt)
            assertEquals("Bearer pultra-jwt", stub.takeRequest().getHeader("Authorization"))
            val resume = authenticated.resume().single()
            assertEquals("/api/media/continue", stub.takeRequest().path)
            assertEquals(128_250L, resume.positionMs)
            assertEquals(TitleRoute("series", "show", preferredEpisode = "ep"), resume.titleRef())
        }
    }

    @Test
    fun discoverSeriesUsesTmdbAndDecodesDetailsAndReleaseMatch() = runBlocking {
        MockWebServer().use { stub ->
            stub.enqueue(response("""[{"kind":"series","tmdbId":219543,"id":430518,"tvdbId":430518,"title":"Сериал","poster":null}]"""))
            stub.enqueue(response("""{"jellyfinId":"","inLibrary":false,"title":"Сериал","seasons":[{"seasonNumber":1,"episodes":[{"seasonNumber":1,"episodeNumber":2,"title":"Эпизод","jellyfinId":null,"played":false}]}]}"""))
            stub.enqueue(response("""[{"guid":"a","title":"S01","indexer":"Tracker","indexerId":"tracker","seeders":3,"match":{"block":true}}]"""))
            val api = PultraApi(stub.url("/"), "jwt")
            val item = api.discover("Шоу & фильм").single()
            assertEquals("Шоу & фильм", stub.takeRequest().requestUrl?.queryParameter("q"))
            val detail = api.detail(item.titleRef())
            assertEquals("/api/media/discover/detail/series/219543?idType=tmdb", stub.takeRequest().path)
            assertEquals(2, detail.seasons.single().episodes.single().episodeNumber)
            assertNull(detail.seasons.single().episodes.single().jellyfinId)
            val release = api.releases(io.pultra.tv.data.ReleaseQuery("series", 219543, 1)).single()
            assertEquals("tracker", release.indexerId?.content)
            assertTrue(release.match?.block == true)
        }
    }

    @Test
    fun authenticatesOnlyPultraStreamsAndPostsPlaybackPosition() = runBlocking {
        MockWebServer().use { stub ->
            stub.enqueue(response("""{"url":"/api/media/jellyfin/Videos/abc/master.m3u8","playSessionId":"p1","mediaSourceId":"m1","tracks":[{"index":3,"type":"Audio","label":"Русский"}]}"""))
            stub.enqueue(MockResponse().setResponseCode(206).setBody("bytes"))
            stub.enqueue(response("""{"ok":true,"linked":true}"""))
            val api = PultraApi(stub.url("/"), "jwt")
            val info = api.hls("abc", audioIndex = 3, subtitleIndex = -1)
            assertEquals("/api/media/play/abc?client=tv&audioIndex=3&subtitleIndex=-1", stub.takeRequest().path)
            assertEquals("Русский", info.tracks.single().label)
            assertEquals("/api/media/jellyfin/Videos/abc/master.m3u8", api.hlsUrl(info.url).encodedPath)
            assertThrows(IllegalArgumentException::class.java) { api.hlsUrl("https://other.example/master.m3u8") }

            val client = api.mediaClient()
            val request = Request.Builder().url(api.directUrl("abc")).header("Range", "bytes=20-").build()
            client.newCall(request).execute().use { assertEquals(206, it.code) }
            val direct = stub.takeRequest()
            assertEquals("/api/media/direct/abc", direct.path)
            assertEquals("Bearer jwt", direct.getHeader("Authorization"))
            assertEquals("bytes=20-", direct.getHeader("Range"))
            assertThrows(IOException::class.java) {
                client.newCall(Request.Builder().url(stub.url("/api/auth/me")).build()).execute()
            }

            api.report("stop", PlaybackReport("abc", "p1", "m1", 51.25, 100.0, true, "Transcode"))
            val event = stub.takeRequest()
            assertEquals("/api/media/playback/stop", event.path)
            assertTrue(event.body.readUtf8().contains("\"positionSeconds\":51.25"))
        }
    }

    @Test
    fun translatesAuthError() = runBlocking {
        MockWebServer().use { stub ->
            stub.enqueue(response("""{"error":"approval pending","code":"APPROVAL_PENDING"}""").setResponseCode(403))
            val error = runCatching { PultraApi(stub.url("/")).login("viewer", "password") }.exceptionOrNull() as PultraException
            assertEquals(403, error.status)
            assertEquals("Доступ ожидает одобрения", error.message)
        }
    }

    private fun response(json: String) = MockResponse().setHeader("Content-Type", "application/json").setBody(json)
}
