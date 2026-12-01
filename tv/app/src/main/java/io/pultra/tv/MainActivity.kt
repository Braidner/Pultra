package io.pultra.tv

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.NavDestination.Companion.hasRoute
import androidx.navigation.toRoute
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.darkColorScheme
import io.pultra.tv.data.StoredSession
import io.pultra.tv.data.TitleRoute
import io.pultra.tv.data.WatchQueue
import io.pultra.tv.ui.ConnectScreen
import io.pultra.tv.ui.DetailScreen
import io.pultra.tv.ui.HomeScreen
import io.pultra.tv.ui.Ink
import io.pultra.tv.ui.LibraryScreen
import io.pultra.tv.ui.NavigationBar
import io.pultra.tv.ui.Page
import io.pultra.tv.ui.Panel
import io.pultra.tv.ui.PlaybackScreen
import io.pultra.tv.ui.Red
import io.pultra.tv.ui.SearchScreen
import io.pultra.tv.ui.SettingsScreen
import io.pultra.tv.ui.Tab
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.serialization.Serializable

class MainActivity : ComponentActivity() {
    private val model: TvViewModel by viewModels {
        object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST")
            override fun <T : ViewModel> create(modelClass: Class<T>): T =
                TvViewModel(PreferencesStore(applicationContext)) as T
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        WindowCompat.getInsetsController(window, window.decorView).apply {
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            hide(WindowInsetsCompat.Type.systemBars())
        }
        setContent {
            val state by model.state.collectAsStateWithLifecycle()
            MaterialTheme(colorScheme = darkColorScheme(primary = Red, background = Page, surface = Panel, onSurface = Ink)) {
                Column(Modifier.fillMaxSize().background(Page)) {
                    val session = state.session
                    if (session == null) ConnectScreen(state, model::checkServer, model::login)
                    else key(session) { MediaNavigation(state, session, model) }
                }
            }
        }
    }
}

@Serializable
private object Playing

private val reportingScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

@Composable
private fun MediaNavigation(state: TvState, session: StoredSession, model: TvViewModel) {
    val nav = rememberNavController()
    val api = remember(session) { model.api(session) }
    val open: (TitleRoute) -> Unit = { nav.navigate(it) { launchSingleTop = true } }
    val play: (WatchQueue) -> Unit = {
        model.watch(it)
        nav.navigate(Playing) { launchSingleTop = true }
    }
    val switch: (Tab) -> Unit = { tab ->
        nav.navigate(tab.name) {
            launchSingleTop = true
            restoreState = true
            popUpTo(Tab.Home.name) { saveState = true }
        }
    }
    NavHost(nav, startDestination = Tab.Home.name, modifier = Modifier.fillMaxSize()) {
        Tab.entries.forEach { tab ->
            composable(tab.name) {
                Column(Modifier.fillMaxSize()) {
                    NavigationBar(tab, switch, focusOnEnter = true)
                    when (tab) {
                        Tab.Home -> HomeScreen(api, state, open, play, model::refresh)
                        Tab.Library -> LibraryScreen(api, state, open, model::refresh)
                        Tab.Search -> SearchScreen(api, state, model::search, open)
                        Tab.Settings -> SettingsScreen(state, model::logout)
                    }
                }
            }
        }
        composable<TitleRoute> {
            DetailScreen(it.toRoute<TitleRoute>(), api, state.resume, { nav.popBackStack() }, play)
        }
        composable<Playing> {
            val queue = state.watchQueue
            if (queue == null) {
                androidx.compose.runtime.LaunchedEffect(Unit) {
                    if (nav.currentDestination?.hasRoute<Playing>() == true) nav.popBackStack()
                }
            } else {
                PlaybackScreen(api, queue, state.playbackWarning, reportingScope, reportWarning = { failed ->
                    model.progressError(if (failed) "Не удалось синхронизировать прогресс просмотра" else null)
                }, apiError = model::checkPlaybackProfile) { sync ->
                    nav.popBackStack()
                    model.finishPlayback(sync)
                }
            }
        }
    }
}
