package io.pultra.tv.player

import android.content.Context
import android.os.SystemClock
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import io.pultra.tv.attempt
import io.pultra.tv.data.PultraApi
import io.pultra.tv.data.WatchQueue
import io.pultra.tv.tvMessage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

internal data class TrackChoice(val label: String, val active: Boolean, val choose: () -> Unit)

internal data class PlayerState(
    val queue: WatchQueue,
    val method: PlayMethod? = null,
    val loading: Boolean = true,
    val playing: Boolean = false,
    val positionMs: Long = 0,
    val durationMs: Long = 0,
    val audio: List<TrackChoice> = emptyList(),
    val subtitles: List<TrackChoice> = emptyList(),
    val error: String? = null,
)

@OptIn(UnstableApi::class)
internal class PlayerController(
    context: Context,
    private val api: PultraApi,
    queue: WatchQueue,
    private val screenScope: CoroutineScope,
    private val reportingScope: CoroutineScope,
    private val reportWarning: (Boolean) -> Unit,
    private val apiError: (Throwable) -> Unit,
) {
    private val mutableState = MutableStateFlow(PlayerState(queue))
    val state = mutableState.asStateFlow()
    val player = ExoPlayer.Builder(context).setMediaSourceFactory(
        DefaultMediaSourceFactory(context).setDataSourceFactory(OkHttpDataSource.Factory(api.mediaClient())),
    ).build()

    private val reporter = ProgressReporter(reportingScope, { api.report(it.name, it.body) }, reportWarning)
    private var cycle: ProgressCycle? = null
    private var stream: Stream? = null
    private var opening: Job? = null
    private var closed = false
    private var inForeground = true
    private var audioIndex: Int? = null
    private var subtitleIndex: Int? = null
    private var retryPosition = queue.video.positionMs
    private var retryMethod = PlayMethod.DirectPlay

    init {
        player.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                update()
                if (stream == null) return
                if (playbackState == Player.STATE_READY) {
                    reporter.send(cycle?.ready(position(), SystemClock.elapsedRealtime()))
                }
                if (playbackState == Player.STATE_ENDED) {
                    stopReport()
                    mutableState.update { it.copy(playing = false) }
                }
            }

            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                update()
                reporter.send(cycle?.progress(position(), SystemClock.elapsedRealtime(), immediate = true))
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) = update()

            override fun onPositionDiscontinuity(
                oldPosition: Player.PositionInfo, newPosition: Player.PositionInfo, reason: Int,
            ) {
                if (reason == Player.DISCONTINUITY_REASON_SEEK) {
                    update()
                    reporter.send(cycle?.progress(position(), SystemClock.elapsedRealtime(), immediate = true))
                }
            }

            override fun onTracksChanged(tracks: Tracks) {
                val method = stream?.method ?: return
                if (method == PlayMethod.DirectPlay && listOf(C.TRACK_TYPE_VIDEO, C.TRACK_TYPE_AUDIO).any {
                        tracks.containsType(it) && !tracks.isTypeSupported(it)
                    }) {
                    fallback()
                } else {
                    refreshTracks()
                }
            }

            override fun onPlayerError(error: PlaybackException) {
                val method = stream?.method ?: return
                if (method.fallback() != null) fallback()
                else {
                    if (player.duration > 0) retryPosition = player.currentPosition
                    stopReport()
                    mutableState.update { it.copy(error = "Не удалось воспроизвести HLS-поток Jellyfin", loading = false) }
                }
            }
        })
        open(PlayMethod.DirectPlay, queue.video.positionMs)
    }

    fun tick() {
        if (closed) return
        update()
        if (player.isPlaying) reporter.send(cycle?.progress(position(), SystemClock.elapsedRealtime()))
    }

    fun toggle() {
        if (state.value.error != null || player.currentMediaItem == null) return
        if (player.playbackState == Player.STATE_ENDED) {
            open(stream?.method ?: PlayMethod.DirectPlay, 0)
        } else {
            player.playWhenReady = !player.playWhenReady
        }
    }

    fun foreground() {
        inForeground = true
    }

    fun background() {
        inForeground = false
        if (!closed && player.playWhenReady) player.pause()
    }

    fun seek(deltaMs: Long) {
        if (!player.isCurrentMediaItemSeekable || player.duration <= 0) return
        player.seekTo((player.currentPosition + deltaMs).coerceIn(0, player.duration))
    }

    fun next() {
        val next = state.value.queue.next() ?: return
        stopReport()
        mutableState.update { it.copy(queue = next) }
        audioIndex = null
        subtitleIndex = null
        open(PlayMethod.DirectPlay, next.video.positionMs)
    }

    fun retry() = open(retryMethod, retryPosition)

    fun close(): Deferred<Unit> {
        if (!closed) {
            closed = true
            opening?.cancel()
            stopReport()
            stream = null
            player.release()
        }
        return reporter.finish()
    }

    private fun open(method: PlayMethod, startMs: Long, autoplay: Boolean = true) {
        opening?.cancel()
        stopReport()
        stream = null
        player.stop()
        player.clearMediaItems()
        retryPosition = startMs
        retryMethod = method
        mutableState.update {
            it.copy(method = method, loading = true, error = null, playing = false,
                positionMs = startMs, durationMs = 0, audio = emptyList(), subtitles = emptyList())
        }
        val video = state.value.queue.video
        opening = screenScope.launch {
            val result = attempt {
                when (method) {
                    PlayMethod.DirectPlay -> Stream(api.directUrl(video.id), method)
                    PlayMethod.Transcode -> {
                        val info = api.hls(video.id, audioIndex, subtitleIndex)
                        Stream(api.hlsUrl(info.url), method, info.mediaSourceId, info.playSessionId, info.tracks)
                    }
                }
            }
            val candidate = result.getOrElse { error ->
                apiError(error)
                mutableState.update { it.copy(loading = false, error = error.tvMessage()) }
                return@launch
            }
            stream = candidate
            cycle = ProgressCycle(video, candidate)
            player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
                .clearOverrides().setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false).build()
            val item = MediaItem.Builder().setUri(candidate.url.toString()).apply {
                if (method == PlayMethod.Transcode) setMimeType(MimeTypes.APPLICATION_M3U8)
            }.build()
            player.setMediaItem(item, startMs)
            player.playWhenReady = autoplay && inForeground
            refreshTracks()
            player.prepare()
        }
    }

    private fun fallback() {
        if (stream?.method != PlayMethod.DirectPlay) return
        val position = if (player.duration > 0) player.currentPosition else retryPosition
        val autoplay = player.playWhenReady
        open(PlayMethod.Transcode, position, autoplay)
    }

    private fun stopReport() {
        reporter.send(cycle?.stop(position()))
        cycle = null
    }

    private fun position() = Position(player.currentPosition, player.duration.takeIf { it > 0 } ?: 0, !player.playWhenReady)

    private fun update() {
        val value = position()
        mutableState.update {
            if (stream == null || it.error != null) it else it.copy(
                loading = player.playbackState == Player.STATE_BUFFERING || player.playbackState == Player.STATE_IDLE,
                playing = player.isPlaying,
                positionMs = value.currentMs.coerceAtLeast(0),
                durationMs = value.durationMs,
            )
        }
    }

    private fun refreshTracks() {
        val available = stream?.tracks.orEmpty()
        val audio = available.filter { it.type == "Audio" }.map { track ->
            TrackChoice(track.label, audioIndex == track.index) { changeTracks(track.index, subtitleIndex) }
        }.ifEmpty { localTracks(C.TRACK_TYPE_AUDIO) }
        val serverText = available.filter { it.type == "Subtitle" }
        val subtitles = if (serverText.isEmpty()) localTracks(C.TRACK_TYPE_TEXT) else {
            listOf(TrackChoice("Выключить", subtitleIndex == -1) { changeTracks(audioIndex, -1) }) +
                serverText.map { track ->
                    TrackChoice(track.label, subtitleIndex == track.index) { changeTracks(audioIndex, track.index) }
                }
        }
        mutableState.update { it.copy(audio = audio, subtitles = subtitles) }
    }

    private fun changeTracks(audio: Int?, subtitles: Int?) {
        if (audio == audioIndex && subtitles == subtitleIndex) return
        audioIndex = audio
        subtitleIndex = subtitles
        open(PlayMethod.Transcode, player.currentPosition, player.playWhenReady)
    }

    private fun localTracks(type: Int): List<TrackChoice> {
        val choices = player.currentTracks.groups.filter { it.type == type }.flatMap { group ->
            (0 until group.length).filter { group.isTrackSupported(it) }.map { index ->
                val format = group.getTrackFormat(index)
                val label = format.label ?: listOfNotNull(
                    format.language?.takeUnless { it == "und" },
                    format.codecs,
                ).joinToString(" · ").ifBlank { "Дорожка ${index + 1}" }
                TrackChoice(label, group.isTrackSelected(index)) {
                    player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
                        .setTrackTypeDisabled(type, false)
                        .setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, index)).build()
                    refreshTracks()
                }
            }
        }
        if (type != C.TRACK_TYPE_TEXT || choices.isEmpty()) return choices
        return listOf(TrackChoice("Выключить", choices.none { it.active }) {
            player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
                .clearOverridesOfType(type).setTrackTypeDisabled(type, true).build()
            refreshTracks()
        }) + choices
    }
}
