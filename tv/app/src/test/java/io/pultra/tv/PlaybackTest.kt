package io.pultra.tv

import io.pultra.tv.data.Detail
import io.pultra.tv.data.Episode
import io.pultra.tv.data.ResumeItem
import io.pultra.tv.data.Season
import io.pultra.tv.data.Video
import io.pultra.tv.data.watchQueue
import io.pultra.tv.player.PlayMethod
import io.pultra.tv.player.Position
import io.pultra.tv.player.ProgressCycle
import io.pultra.tv.player.ProgressReporter
import io.pultra.tv.player.Stream
import io.pultra.tv.player.fallback
import kotlinx.coroutines.test.runTest
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PlaybackTest {
    @Test
    fun buildsAvailableEpisodesInViewingOrderAndResumesFirst() {
        val detail = Detail("A show", seasons = listOf(
            Season(2, listOf(Episode(2, 1, "Next season", "ep-3"))),
            Season(1, listOf(Episode(1, 3, "Missing"), Episode(1, 2, "Two", "ep-2"), Episode(1, 1, "One", "ep-1", true))),
        ))
        val queue = checkNotNull(detail.watchQueue(listOf(ResumeItem("ep-2", "Two", "episode", 10, 78.5)), null))
        assertEquals(listOf("ep-1", "ep-2", "ep-3"), queue.videos.map(Video::id))
        assertEquals(78_500L, queue.video.positionMs)
        assertEquals("ep-3", queue.next()?.video?.id)
        assertNull(queue.next()?.next())
        assertEquals("ep-1", detail.watchQueue(emptyList(), "ep-1")?.video?.id)
        assertEquals("ep-2", detail.watchQueue(emptyList(), null)?.video?.id)
    }

    @Test
    fun prefersDirectAndOnlyFallsBackOnce() {
        assertEquals(PlayMethod.Transcode, PlayMethod.DirectPlay.fallback())
        assertNull(PlayMethod.Transcode.fallback())
    }

    @Test
    fun startsReportsPauseseeksAndStopsExactlyOnce() {
        val cycle = ProgressCycle(Video("abc", "Film"), stream(PlayMethod.DirectPlay))
        val start = Position(38_500, 120_000, false)
        assertNull(cycle.ready(start.copy(durationMs = 0), 100))
        assertEquals("start", cycle.ready(start, 100)?.name)
        assertNull(cycle.ready(start, 120))
        assertNull(cycle.progress(start, 10_099))
        assertEquals(38.5, cycle.progress(start, 10_100)?.body?.positionSeconds)
        val paused = start.copy(currentMs = 50_000, paused = true)
        assertTrue(cycle.progress(paused, 10_200, immediate = true)?.body?.isPaused == true)
        assertNull(cycle.progress(paused, 25_000))
        val stop = checkNotNull(cycle.stop(paused))
        assertEquals("stop", stop.name)
        assertEquals("DirectPlay", stop.body.playMethod)
        assertEquals(50.0, stop.body.positionSeconds, 0.001)
        assertNull(cycle.stop(paused))
    }

    @Test
    fun reportsOldStopBeforeNewHlsStartEvenAfterAFailedReport() = runTest {
        val observed = mutableListOf<String>()
        val errors = mutableListOf<Boolean>()
        val reporter = ProgressReporter(this, { event ->
            observed += "${event.body.playMethod}:${event.name}"
            if (observed.size == 1) throw java.io.IOException("offline")
        }, { errors += it })
        val video = Video("abc", "Film")
        val position = Position(40_000, 130_000, false)
        val direct = ProgressCycle(video, stream(PlayMethod.DirectPlay))
        reporter.send(direct.ready(position, 1))
        reporter.send(direct.stop(position))
        val hls = ProgressCycle(video, stream(PlayMethod.Transcode))
        reporter.send(hls.ready(position, 2))
        reporter.send(hls.stop(position))
        reporter.finish().await()
        assertEquals(listOf("DirectPlay:start", "DirectPlay:stop", "Transcode:start", "Transcode:stop"), observed)
        assertEquals(listOf(true, false, false, false), errors)
    }

    private fun stream(method: PlayMethod) = Stream(
        "https://pultra.example/api/media/direct/abc".toHttpUrl(), method, "source", "session",
    )
}
