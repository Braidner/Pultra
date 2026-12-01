package io.pultra.tv.player

import io.pultra.tv.data.PlaybackReport
import io.pultra.tv.data.ServerTrack
import io.pultra.tv.data.Video
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import okhttp3.HttpUrl

internal enum class PlayMethod { DirectPlay, Transcode }

internal data class Stream(
    val url: HttpUrl,
    val method: PlayMethod,
    val sourceId: String? = null,
    val sessionId: String? = null,
    val tracks: List<ServerTrack> = emptyList(),
)

internal fun PlayMethod.fallback() = when (this) {
    PlayMethod.DirectPlay -> PlayMethod.Transcode
    PlayMethod.Transcode -> null
}

internal data class Position(val currentMs: Long, val durationMs: Long, val paused: Boolean)
internal data class PlaybackEvent(val name: String, val body: PlaybackReport)

internal class ProgressCycle(private val video: Video, private val stream: Stream) {
    private var started = false
    private var closed = false
    private var lastReportAt = 0L

    fun ready(position: Position, now: Long): PlaybackEvent? {
        if (started || closed || position.durationMs <= 0) return null
        started = true
        lastReportAt = now
        return event("start", position)
    }

    fun progress(position: Position, now: Long, immediate: Boolean = false): PlaybackEvent? {
        if (!started || closed || position.durationMs <= 0) return null
        if (!immediate && (position.paused || now - lastReportAt < 10_000)) return null
        lastReportAt = now
        return event("progress", position)
    }

    fun stop(position: Position): PlaybackEvent? {
        if (!started || closed) return null
        closed = true
        return event("stop", position.copy(paused = true))
    }

    private fun event(name: String, position: Position) = PlaybackEvent(
        name,
        PlaybackReport(
            itemId = video.id,
            playSessionId = stream.sessionId,
            mediaSourceId = stream.sourceId ?: video.id,
            positionSeconds = position.currentMs.coerceAtLeast(0) / 1_000.0,
            durationSeconds = position.durationMs.coerceAtLeast(0) / 1_000.0,
            isPaused = position.paused,
            playMethod = stream.method.name,
        ),
    )
}

internal class ProgressReporter(
    scope: CoroutineScope,
    report: suspend (PlaybackEvent) -> Unit,
    onError: (Boolean) -> Unit,
) {
    private val events = Channel<PlaybackEvent>(Channel.UNLIMITED)
    private val done = CompletableDeferred<Unit>()

    init {
        scope.launch {
            try {
                for (event in events) {
                    val result = io.pultra.tv.attempt { report(event) }
                    onError(result.isFailure)
                }
            } finally {
                done.complete(Unit)
            }
        }
    }

    fun send(event: PlaybackEvent?) {
        event?.let(events::trySend)
    }

    fun finish(): CompletableDeferred<Unit> {
        events.close()
        return done
    }
}
