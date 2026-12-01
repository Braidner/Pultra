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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusRestorer
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Text
import io.pultra.tv.TvState
import io.pultra.tv.data.LibraryItem
import io.pultra.tv.data.PultraApi
import io.pultra.tv.data.ResumeItem
import io.pultra.tv.data.TitleRoute
import io.pultra.tv.data.Video
import io.pultra.tv.data.WatchQueue

internal enum class Tab(val label: String) {
    Home("Главная"), Library("Библиотека"), Search("Поиск"), Settings("Сервер"),
}

@Composable
internal fun NavigationBar(current: Tab, switch: (Tab) -> Unit, focusOnEnter: Boolean) {
    val requester = remember { FocusRequester() }
    if (focusOnEnter) InitialFocus(requester)
    Row(
        Modifier.fillMaxWidth().background(Page).padding(horizontal = SafeHorizontal, vertical = 13.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(13.dp),
    ) {
        Box(Modifier.padding(end = 16.dp)) { Wordmark() }
        Tab.entries.forEach { tab ->
            TvButton(
                label = tab.label,
                onClick = { switch(tab) },
                modifier = if (tab == current) Modifier.focusRequester(requester) else Modifier,
                active = tab == current,
            )
        }
    }
}

@Composable
internal fun ConnectScreen(state: TvState, check: (String) -> Unit, login: (String, String, String) -> Unit) {
    var server by rememberSaveable(state.savedServer) { mutableStateOf(state.savedServer) }
    var username by rememberSaveable { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    val addressFocus = remember { FocusRequester() }
    val serverCheck = remember { FocusRequester() }
    val signInFocus = remember { FocusRequester() }
    InitialFocus(addressFocus)
    Column(
        Modifier.fillMaxSize().padding(horizontal = SafeHorizontal, vertical = 24.dp),
        verticalArrangement = Arrangement.Center,
    ) {
        Wordmark()
        Text("Подключение к Pultra", Modifier.padding(top = 12.dp, bottom = 15.dp),
            fontSize = 30.sp, color = Ink, fontWeight = FontWeight.Bold)
        Column(Modifier.width(530.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            TvTextField("Адрес сервера", server, { server = it }, Modifier.focusRequester(addressFocus),
                KeyboardType.Uri) { if (server.isNotBlank()) serverCheck.requestFocus() }
            TvTextField("Логин", username, { username = it }) {}
            TvTextField("Пароль", password, { password = it }, keyboardType = KeyboardType.Password) {
                if (server.isNotBlank() && username.isNotBlank() && password.isNotEmpty()) signInFocus.requestFocus()
            }
        }
        Row(Modifier.padding(top = 17.dp), horizontalArrangement = Arrangement.spacedBy(13.dp)) {
            TvButton("Проверить сервер", { check(server) }, Modifier.focusRequester(serverCheck),
                enabled = !state.busy && server.isNotBlank())
            TvButton("Войти", { login(server, username, password) }, Modifier.focusRequester(signInFocus), primary = true,
                enabled = !state.busy && server.isNotBlank() && username.isNotBlank() && password.isNotEmpty())
        }
        Status(
            if (state.busy) "Подключение…" else state.loginMessage.orEmpty(),
            modifier = Modifier.height(30.dp).padding(top = 7.dp),
        )
    }
}

@Composable
internal fun HomeScreen(
    api: PultraApi,
    state: TvState,
    open: (TitleRoute) -> Unit,
    play: (WatchQueue) -> Unit,
    refresh: () -> Unit,
) {
    val library = state.library
    val newest = remember(library) { library.filter { !it.addedAt.isNullOrBlank() }.sortedByDescending { it.addedAt }.take(20) }
    val hero = state.hero
    val heroLibrary = library.firstOrNull()
    val heroId = hero?.seriesId ?: hero?.jellyfinId ?: heroLibrary?.id
    val heroTitle = hero?.title ?: heroLibrary?.name
    val heroRef = hero?.titleRef() ?: heroLibrary?.titleRef()
    val heroResume = hero?.takeIf { it.kind == "episode" && it.seriesId == null }
        ?.let { item -> state.resume.find { it.id == item.itemId } }

    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        item("hero") {
            Box(Modifier.fillMaxWidth().height(286.dp)) {
                Backdrop(heroId?.let { api.poster(it, backdrop = true) }, Modifier.fillMaxSize(),
                    fallback = heroId?.let { api.poster(it) })
                Column(
                    Modifier.align(Alignment.CenterStart).padding(horizontal = SafeHorizontal).fillMaxWidth(0.68f),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Text(hero?.label ?: "Медиатека", color = if (hero == null) SoftInk else LightRed,
                        fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                    Text(heroTitle ?: "Pultra TV", color = Ink, fontWeight = FontWeight.Black, fontSize = 42.sp,
                        lineHeight = 44.sp, maxLines = 3, overflow = TextOverflow.Ellipsis)
                    (hero?.year ?: heroLibrary?.year)?.let { Status(it.toString()) }
                    if (heroResume != null) {
                        TvButton("Продолжить с ${clock(heroResume.positionMs)}", { play(heroResume.singleQueue()) },
                            primary = true)
                    } else if (heroRef != null) {
                        TvButton("Открыть", { open(heroRef) }, primary = true)
                    } else {
                        TvButton("Обновить", refresh, enabled = !state.loading)
                    }
                }
            }
        }
        if (state.libraryError != null || state.library.isEmpty()) {
            item("status") {
                Status(
                    state.libraryError ?: if (state.loading) "Загрузка медиатеки…" else "Медиатека Jellyfin пуста",
                    error = state.libraryError != null,
                    modifier = Modifier.padding(horizontal = SafeHorizontal),
                )
            }
        }
        state.playbackWarning?.let { warning ->
            item("progress-warning") { Status(warning, error = true, modifier = Modifier.padding(horizontal = SafeHorizontal)) }
        }
        item("resume") {
            PosterRail("Продолжить просмотр", state.resume.map { item ->
                Tile(
                    item.id,
                    item.title,
                    api.poster(item.seriesId ?: item.id),
                    if (item.positionMs > 0) clock(item.positionMs) else "${item.positionPct}%",
                    progress = item.positionPct,
                ) {
                    if (item.kind == "episode" && item.seriesId != null) open(item.titleRef())
                    else play(item.singleQueue())
                }
            })
        }
        item("movies") { PosterRail("Фильмы", library.filter { it.kind == "movie" }.take(24).map { it.tile(api, open) }) }
        item("series") { PosterRail("Сериалы", library.filter { it.kind == "series" }.take(24).map { it.tile(api, open) }) }
        item("recent") { PosterRail("Недавно добавленные", newest.map { it.tile(api, open) }) }
    }
}

@Composable
internal fun LibraryScreen(api: PultraApi, state: TvState, open: (TitleRoute) -> Unit, refresh: () -> Unit) {
    var type by rememberSaveable { mutableStateOf("all") }
    val entries = remember(state.library, type) {
        state.library.filter { type == "all" || it.kind == type }
    }
    LazyVerticalGrid(
        columns = GridCells.Adaptive(124.dp),
        modifier = Modifier.fillMaxSize().focusRestorer(),
        contentPadding = PaddingValues(start = SafeHorizontal, end = SafeHorizontal, top = 13.dp, bottom = 30.dp),
        verticalArrangement = Arrangement.spacedBy(15.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item(span = { GridItemSpan(maxLineSpan) }) {
            Row(horizontalArrangement = Arrangement.spacedBy(13.dp), verticalAlignment = Alignment.CenterVertically) {
                TvButton("Всё", { type = "all" }, active = type == "all")
                TvButton("Фильмы", { type = "movie" }, active = type == "movie")
                TvButton("Сериалы", { type = "series" }, active = type == "series")
                TvButton("Обновить", refresh, enabled = !state.loading)
            }
        }
        if (entries.isEmpty() || state.libraryError != null) {
            item(span = { GridItemSpan(maxLineSpan) }) {
                Status(state.libraryError ?: if (state.loading) "Загрузка…" else "В этом разделе пока пусто",
                    error = state.libraryError != null)
            }
        }
        items(entries, key = LibraryItem::id) { PosterCard(it.tile(api, open)) }
    }
}

@Composable
internal fun SearchScreen(api: PultraApi, state: TvState, search: (String) -> Unit, open: (TitleRoute) -> Unit) {
    var text by rememberSaveable { mutableStateOf(state.searchQuery) }
    val local = state.librarySearch()
    val libraryKeys = remember(state.library) { state.library.map { it.kind to it.tmdbId }.toSet() }
    val discoverItems = state.discoverItems.filter { (it.kind to it.tmdbId) !in libraryKeys }
    LazyColumn(
        Modifier.fillMaxSize(),
        verticalArrangement = Arrangement.spacedBy(13.dp),
        contentPadding = PaddingValues(top = 13.dp, bottom = 30.dp),
    ) {
        item("search") {
            Row(Modifier.padding(horizontal = SafeHorizontal), horizontalArrangement = Arrangement.spacedBy(14.dp),
                verticalAlignment = Alignment.Bottom) {
                TvTextField("Поиск по медиатеке и каталогу", text, { text = it }, Modifier.width(440.dp)) { search(text) }
                TvButton("Найти", { search(text) }, primary = true, enabled = text.isNotBlank())
            }
        }
        if (state.searchQuery.isNotBlank()) {
            item("local") {
                PosterRail("В библиотеке", local.map { it.tile(api, open) })
                if (local.isEmpty()) Status("В библиотеке ничего не найдено", modifier = Modifier.padding(horizontal = SafeHorizontal))
            }
            item("discover") {
                PosterRail("Дискавери", discoverItems.map { item ->
                    Tile("${item.kind}:${item.tmdbId}", item.title, api.remotePoster(item.poster), item.year?.toString()) {
                        open(item.titleRef())
                    }
                })
                when {
                    state.discoverLoading -> Status("Поиск в каталоге…", modifier = Modifier.padding(horizontal = SafeHorizontal))
                    state.discoverError != null -> Status("Каталог. ${state.discoverError}", error = true,
                        modifier = Modifier.padding(horizontal = SafeHorizontal))
                    discoverItems.isEmpty() -> Status("В каталоге нет дополнительных результатов",
                        modifier = Modifier.padding(horizontal = SafeHorizontal))
                }
            }
        }
    }
}

@Composable
internal fun SettingsScreen(state: TvState, logout: () -> Unit) {
    val session = state.session ?: return
    Column(Modifier.padding(horizontal = SafeHorizontal, vertical = 24.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Heading("Сервер Pultra")
        Status(session.server)
        Status("Пользователь · ${session.username}")
        state.jellyfinWarning?.let { Status(it, error = true) }
        TvButton("Выйти / сменить сервер", logout)
    }
}

private fun LibraryItem.tile(api: PultraApi, open: (TitleRoute) -> Unit) =
    Tile(id, name, api.poster(id), year?.toString()) { open(titleRef()) }

private fun ResumeItem.singleQueue() = WatchQueue(listOf(Video(id, title, positionMs)), 0)
