package io.pultra.tv.ui

import android.view.KeyEvent as AndroidKey
import android.view.ViewGroup
import android.view.WindowManager
import androidx.activity.compose.BackHandler
import androidx.annotation.OptIn
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.PlayerView
import io.pultra.tv.data.PultraApi
import io.pultra.tv.data.WatchQueue
import io.pultra.tv.player.PlayMethod
import io.pultra.tv.player.PlayerController
import io.pultra.tv.player.TrackChoice
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.delay

@kotlin.OptIn(ExperimentalLayoutApi::class)
@OptIn(UnstableApi::class)
@Composable
internal fun PlaybackScreen(
    api: PultraApi,
    queue: WatchQueue,
    warning: String?,
    reportingScope: CoroutineScope,
    reportWarning: (Boolean) -> Unit,
    apiError: (Throwable) -> Unit,
    exit: (Deferred<Unit>) -> Unit,
) {
    val context = LocalContext.current
    val view = LocalView.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val scope = rememberCoroutineScope()
    val controller = remember(api, queue) {
        PlayerController(context.applicationContext, api, queue, scope, reportingScope, reportWarning, apiError)
    }
    val player by controller.state.collectAsStateWithLifecycle()
    var controls by remember { mutableStateOf(true) }
    var trackMenu by remember { mutableStateOf<String?>(null) }
    var interaction by remember { mutableIntStateOf(0) }
    val playButton = remember { FocusRequester() }
    val screenFocus = remember { FocusRequester() }
    fun exitPlayer() = exit(controller.close())

    DisposableEffect(controller, lifecycle, view) {
        val window = (view.context as? android.app.Activity)?.window
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_START) controller.foreground()
            if (event == Lifecycle.Event.ON_STOP) controller.background()
        }
        window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        view.keepScreenOn = true
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            view.keepScreenOn = false
            controller.close()
        }
    }
    LaunchedEffect(controller) {
        while (true) {
            controller.tick()
            delay(250)
        }
    }
    LaunchedEffect(interaction, controls, trackMenu, player.playing, player.error) {
        if (controls && trackMenu == null && player.playing && player.error == null) {
            delay(5_500)
            controls = false
        }
    }
    LaunchedEffect(player.error) {
        if (player.error != null) controls = true
    }
    BackHandler {
        when {
            trackMenu != null -> trackMenu = null
            controls && player.error == null -> controls = false
            else -> exitPlayer()
        }
    }

    Box(
        Modifier.fillMaxSize().background(Color.Black).onPreviewKeyEvent { event ->
            if (trackMenu != null) return@onPreviewKeyEvent false
            val native = event.nativeKeyEvent.keyCode
            val mediaKey = native in listOf(AndroidKey.KEYCODE_MEDIA_PLAY_PAUSE, AndroidKey.KEYCODE_MEDIA_PLAY,
                AndroidKey.KEYCODE_MEDIA_PAUSE, AndroidKey.KEYCODE_MEDIA_REWIND, AndroidKey.KEYCODE_MEDIA_FAST_FORWARD)
            if (mediaKey) {
                if (event.type == KeyEventType.KeyUp) {
                    when (native) {
                        AndroidKey.KEYCODE_MEDIA_REWIND -> controller.seek(-15_000)
                        AndroidKey.KEYCODE_MEDIA_FAST_FORWARD -> controller.seek(15_000)
                        AndroidKey.KEYCODE_MEDIA_PLAY -> if (!player.playing) controller.toggle()
                        AndroidKey.KEYCODE_MEDIA_PAUSE -> if (player.playing) controller.toggle()
                        else -> controller.toggle()
                    }
                    interaction++
                }
                return@onPreviewKeyEvent true
            }
            if (event.key !in listOf(Key.DirectionLeft, Key.DirectionRight, Key.DirectionUp, Key.DirectionDown,
                    Key.DirectionCenter, Key.Enter)) return@onPreviewKeyEvent false
            if (controls) {
                interaction++
                return@onPreviewKeyEvent false
            }
            if (event.type == KeyEventType.KeyUp) {
                when (event.key) {
                    Key.DirectionLeft -> controller.seek(-15_000)
                    Key.DirectionRight -> controller.seek(15_000)
                    else -> controls = true
                }
            }
            true
        },
    ) {
        AndroidView(
            factory = {
                PlayerView(it).apply {
                    this.player = controller.player
                    useController = false
                    isFocusable = false
                    descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
                }
            },
            modifier = Modifier.fillMaxSize(),
            onRelease = { it.player = null },
            update = { it.player = controller.player },
        )
        if (controls && trackMenu == null) {
            InitialFocus(playButton)
            Column(
                Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                    .background(Brush.verticalGradient(listOf(Color.Transparent, Color(0xF509090D))))
                    .padding(start = SafeHorizontal, end = SafeHorizontal, top = 38.dp, bottom = 24.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Heading(player.queue.video.title)
                val playbackError = player.error
                val playbackStatus = when {
                    playbackError != null -> playbackError
                    warning != null -> warning
                    player.loading -> "Загрузка видео…"
                    player.method == PlayMethod.DirectPlay -> "Direct Play"
                    else -> "HLS · Jellyfin"
                }
                Status(playbackStatus, error = player.error != null || warning != null)
                Timeline(player.positionMs, player.durationMs, controller::seek)
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(11.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (player.error != null) {
                        TvButton("Повторить", controller::retry, Modifier.focusRequester(playButton), primary = true)
                    } else {
                        TvButton(if (player.playing) "Пауза" else "Воспроизвести", controller::toggle,
                            Modifier.focusRequester(playButton), primary = true)
                    }
                    TvButton("−15 с", { controller.seek(-15_000) }, enabled = player.durationMs > 0)
                    TvButton("+15 с", { controller.seek(15_000) }, enabled = player.durationMs > 0)
                    TvButton("Аудио", { trackMenu = "Аудиодорожки" }, enabled = player.audio.isNotEmpty())
                    TvButton("Субтитры", { trackMenu = "Субтитры" }, enabled = player.subtitles.isNotEmpty())
                    if (player.queue.next() != null) TvButton("Следующая серия", controller::next)
                    TvButton("Выйти", ::exitPlayer)
                }
            }
        } else if (trackMenu == null) {
            InitialFocus(screenFocus)
            Box(Modifier.fillMaxSize().focusRequester(screenFocus).focusable())
        }

        trackMenu?.let { menu ->
            val options = if (menu == "Аудиодорожки") player.audio else player.subtitles
            TrackMenu(menu, options, close = { trackMenu = null })
        }
    }
}

@Composable
private fun Timeline(position: Long, duration: Long, seek: (Long) -> Unit) {
    val fraction = if (duration > 0) (position.toFloat() / duration).coerceIn(0f, 1f) else 0f
    var focused by remember { mutableStateOf(false) }
    Row(
        Modifier.fillMaxWidth()
            .onFocusChanged { focused = it.isFocused }
            .onPreviewKeyEvent {
                val delta = when (it.key) {
                    Key.DirectionLeft -> -15_000L
                    Key.DirectionRight -> 15_000L
                    else -> return@onPreviewKeyEvent false
                }
                if (it.type == KeyEventType.KeyDown) seek(delta)
                true
            }
            .semantics {
                contentDescription = "Таймлайн просмотра"
                progressBarRangeInfo = ProgressBarRangeInfo(fraction, 0f..1f)
            }
            .border(1.dp, if (focused) LightRed else Color.Transparent, CardShape)
            .focusable(enabled = duration > 0)
            .padding(7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Status(clock(position))
        Box(Modifier.weight(1f).height(if (focused) 7.dp else 5.dp).background(Raised, CardShape)) {
            Box(Modifier.fillMaxWidth(fraction).height(if (focused) 7.dp else 5.dp).background(Red, CardShape))
        }
        Status(clock(duration))
    }
}

@Composable
private fun TrackMenu(title: String, choices: List<TrackChoice>, close: () -> Unit) {
    val back = remember { FocusRequester() }
    InitialFocus(back)
    Box(Modifier.fillMaxSize().background(Page.copy(alpha = 0.9f)), contentAlignment = Alignment.Center) {
        LazyColumn(
            Modifier.widthIn(min = 375.dp, max = 640.dp).background(Panel, CardShape),
            contentPadding = PaddingValues(22.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            item {
                Row(horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    TvButton("Назад", close, Modifier.focusRequester(back))
                    Heading(title)
                }
            }
            itemsIndexed(choices) { _, option ->
                TvButton(option.label, { option.choose(); close() }, active = option.active, modifier = Modifier.fillMaxWidth())
            }
        }
    }
}
