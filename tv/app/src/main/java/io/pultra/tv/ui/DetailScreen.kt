package io.pultra.tv.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Text
import io.pultra.tv.attempt
import io.pultra.tv.data.Detail
import io.pultra.tv.data.PultraApi
import io.pultra.tv.data.Release
import io.pultra.tv.data.ReleaseGrab
import io.pultra.tv.data.ReleaseQuery
import io.pultra.tv.data.ResumeItem
import io.pultra.tv.data.TitleRoute
import io.pultra.tv.data.WatchQueue
import io.pultra.tv.data.watchQueue
import io.pultra.tv.tvMessage
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.serialization.json.contentOrNull
import java.util.Locale

@Composable
internal fun DetailScreen(
    route: TitleRoute,
    api: PultraApi,
    resume: List<ResumeItem>,
    back: () -> Unit,
    play: (WatchQueue) -> Unit,
) {
    var detail by remember(route) { mutableStateOf<Detail?>(null) }
    var effectiveRoute by remember(route) { mutableStateOf(route) }
    var error by remember(route) { mutableStateOf<String?>(null) }
    var revision by remember(route) { mutableIntStateOf(0) }
    LaunchedEffect(route, api, revision) {
        error = null
        attempt {
            val loaded = api.detail(route)
            val target = loaded.seriesTarget
            if (target != null) {
                val series = TitleRoute("series", target.jellyfinId, preferredEpisode = target.episodeId)
                effectiveRoute = series
                api.detail(series)
            } else loaded
        }.onSuccess { detail = it }.onFailure { error = it.tvMessage() }
    }
    val backFocus = remember { FocusRequester() }
    val media = detail
    if (media == null) {
        InitialFocus(backFocus)
        Column(Modifier.padding(horizontal = SafeHorizontal, vertical = 28.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
            TvButton("Назад", back, Modifier.focusRequester(backFocus))
            Status(error ?: "Загрузка…", error = error != null)
            if (error != null) TvButton("Повторить", { revision++ }, primary = true)
        }
        return
    }
    val queue = media.watchQueue(resume, effectiveRoute.preferredEpisode)
    val preferredSeason = queue?.let { q -> media.seasons.find { season -> season.episodes.any { it.jellyfinId == q.video.id } } }
    var selectedSeason by rememberSaveable(route.id) {
        mutableIntStateOf(preferredSeason?.seasonNumber ?: media.seasons.firstOrNull()?.seasonNumber ?: 0)
    }
    val season = media.seasons.find { it.seasonNumber == selectedSeason }
    val releaseId = media.tmdbId ?: effectiveRoute.takeIf { it.discover }?.id?.toIntOrNull()
    val releaseQuery = releaseId?.let { id ->
        if (effectiveRoute.kind == "series" && season == null) null
        else ReleaseQuery(effectiveRoute.kind, id, season?.seasonNumber)
    }
    var releases by remember(releaseQuery) { mutableStateOf(emptyList<Release>()) }
    var chosen by remember(releaseQuery) { mutableStateOf<Release?>(null) }
    var busy by remember(releaseQuery) { mutableStateOf(false) }
    var releaseStatus by remember(releaseQuery) { mutableStateOf<String?>(null) }
    var releaseError by remember(releaseQuery) { mutableStateOf(false) }
    var releaseJob by remember { mutableStateOf<Job?>(null) }
    val scope = rememberCoroutineScope()
    fun findReleases() {
        val query = releaseQuery ?: return
        releaseJob?.cancel()
        busy = true
        releaseStatus = "Ищем релизы…"
        releaseError = false
        chosen = null
        releaseJob = scope.launch {
            attempt { api.releases(query) }.onSuccess {
                releases = it.filter { release -> release.match?.block != true }
                releaseStatus = if (releases.isEmpty()) "Подходящие релизы не найдены" else null
            }.onFailure {
                releaseError = true
                releaseStatus = it.tvMessage()
            }
            busy = false
        }
    }

    val primaryFocus = remember(route) { FocusRequester() }
    InitialFocus(primaryFocus)
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(bottom = 30.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item("hero") {
            val jellyfinId = media.jellyfinId.takeIf(String::isNotBlank)
            val poster = api.remotePoster(media.posterRemote)
            val backdrop = api.remotePoster(media.backdropRemote, backdrop = true)
            Box(Modifier.fillMaxWidth().heightIn(min = 310.dp)) {
                Backdrop(backdrop ?: jellyfinId?.let { api.poster(it, backdrop = true) }, Modifier.matchParentSize(),
                    fallback = poster ?: jellyfinId?.let { api.poster(it) })
                Column(
                    Modifier.fillMaxWidth().padding(horizontal = SafeHorizontal, vertical = 26.dp),
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    TvButton("Назад", back, if (queue == null && releaseQuery == null) Modifier.focusRequester(primaryFocus) else Modifier)
                    Row(horizontalArrangement = Arrangement.spacedBy(22.dp), verticalAlignment = Alignment.CenterVertically) {
                        Art(poster ?: jellyfinId?.let { api.poster(it) }, Modifier.width(118.dp).height(169.dp).clip(CardShape))
                        Column(Modifier.fillMaxWidth(0.83f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            val metadata = listOfNotNull(
                                media.year?.toString(),
                                media.runtime?.takeIf { it > 0 }?.let { "$it мин" },
                                media.rating?.let { String.format(Locale.ROOT, "★ %.1f", it) },
                            )
                            Text(media.title, color = Ink, fontSize = 38.sp, lineHeight = 41.sp, fontWeight = FontWeight.Black)
                            if (metadata.isNotEmpty()) Text(metadata.joinToString("  ·  "), color = Gold, fontSize = 15.sp)
                            if (!media.overview.isNullOrBlank()) {
                                Text(media.overview, color = Ink, fontSize = 16.sp, lineHeight = 22.sp)
                            }
                            if (queue != null) {
                                val label = if (queue.video.positionMs > 0) "Продолжить с ${clock(queue.video.positionMs)}" else "Смотреть"
                                TvButton(label, { play(queue) }, Modifier.focusRequester(primaryFocus), primary = true)
                                if (effectiveRoute.kind == "series") Status(queue.video.title)
                            } else {
                                Status(if (media.inLibrary) "Эпизоды ещё недоступны" else "Тайтла пока нет в библиотеке")
                                if (releaseQuery != null) {
                                    TvButton("Найти релиз", ::findReleases, Modifier.focusRequester(primaryFocus), primary = true,
                                        enabled = !busy)
                                }
                            }
                        }
                    }
                }
            }
        }
        if (media.seasons.isNotEmpty()) {
            item("seasons") {
                LazyRow(contentPadding = PaddingValues(horizontal = SafeHorizontal, vertical = 7.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    items(media.seasons, key = { it.seasonNumber }) { item ->
                        TvButton(if (item.seasonNumber == 0) "Спецвыпуски" else "Сезон ${item.seasonNumber}", {
                            if (selectedSeason != item.seasonNumber) {
                                releaseJob?.cancel()
                                selectedSeason = item.seasonNumber
                            }
                        }, active = selectedSeason == item.seasonNumber)
                    }
                }
            }
        }
        if (queue != null && releaseQuery != null && season?.episodes?.none { !it.jellyfinId.isNullOrBlank() } == true) {
            item("find") {
                TvButton("Найти релиз сезона", ::findReleases, Modifier.padding(horizontal = SafeHorizontal),
                    enabled = !busy)
            }
        }
        releaseStatus?.let { status ->
            item("release-status") { Status(status, error = releaseError, modifier = Modifier.padding(horizontal = SafeHorizontal)) }
        }
        items(releases, key = { "${it.indexer}:${it.guid}" }) { release ->
            Column(Modifier.padding(horizontal = SafeHorizontal), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                ReleaseRow(release, chosen == release, { chosen = release })
                if (chosen == release && releaseQuery != null) {
                    TvButton("Добавить в загрузки", {
                        busy = true
                        releaseStatus = "Отправляем в загрузки…"
                        releaseError = false
                        releaseJob = scope.launch {
                            attempt {
                                api.grab(ReleaseGrab(
                                    releaseQuery.type, releaseQuery.id, release.guid,
                                    release.indexerId?.contentOrNull ?: release.indexer, releaseQuery.seasonNumber,
                                ))
                            }.onSuccess {
                                releaseStatus = "Релиз добавлен. Он появится в библиотеке после загрузки и сканирования."
                                releases = emptyList()
                                chosen = null
                            }.onFailure {
                                releaseError = true
                                releaseStatus = it.tvMessage()
                            }
                            busy = false
                        }
                    }, primary = true, enabled = !busy)
                }
            }
        }
        if (season != null) {
            items(season.episodes, key = { "episode:${it.seasonNumber}:${it.episodeNumber}" }) { episode ->
                val episodeQueue = episode.jellyfinId?.let { media.watchQueue(resume, it) }
                Row(Modifier.fillMaxWidth().padding(horizontal = SafeHorizontal), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                    if (episodeQueue != null) {
                        val label = if (episodeQueue.video.positionMs > 0) {
                            "Серия ${episode.episodeNumber} · ${clock(episodeQueue.video.positionMs)}"
                        } else "Серия ${episode.episodeNumber}"
                        TvButton(label, { play(episodeQueue) }, active = episodeQueue.video.id == queue?.video?.id)
                    } else {
                        Status("Серия ${episode.episodeNumber}")
                    }
                    Column {
                        Text(episode.title, color = Ink, fontSize = 16.sp)
                        when {
                            episode.played -> Status("Просмотрено")
                            episodeQueue == null -> Status("Нет в медиатеке")
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ReleaseRow(release: Release, selected: Boolean, select: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().background(Panel, CardShape).padding(10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        TvButton("Выбрать", select, active = selected)
        Column {
            Text(release.title, color = Ink, fontSize = 15.sp)
            Status("${release.indexer} · ${release.seeders} раздают")
        }
    }
}
