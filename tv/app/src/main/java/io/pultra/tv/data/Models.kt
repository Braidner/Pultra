package io.pultra.tv.data

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonPrimitive

@Serializable
data class StoredSession(val server: String, val token: String, val username: String)

@Serializable
data class LoginInput(val username: String, val password: String)

@Serializable
data class PultraUser(val username: String, val jellyfinAuthStatus: String? = null)

@Serializable
data class LoginResult(val token: String, val user: PultraUser)

@Serializable
data class SetupStatus(val setupRequired: Boolean)

@Serializable
data class LibraryItem(
    val id: String,
    val name: String,
    val type: String,
    val year: Int? = null,
    val rating: Double? = null,
    val tmdbId: Int? = null,
    val addedAt: String? = null,
) {
    val kind get() = if (type == "Series") "series" else "movie"
    fun titleRef() = TitleRoute(kind, id)
}

@Serializable
data class ResumeItem(
    val id: String,
    val title: String,
    val kind: String,
    val positionPct: Int,
    val positionSeconds: Double? = null,
    val year: Int? = null,
    val seriesId: String? = null,
) {
    val positionMs get() = ((positionSeconds ?: 0.0) * 1_000).toLong().coerceAtLeast(0)
    fun titleRef() = if (kind == "episode" && seriesId != null) {
        TitleRoute("series", seriesId, preferredEpisode = id)
    } else {
        TitleRoute("movie", id)
    }
}

@Serializable
data class HomeResponse(val hero: HomeHero? = null)

@Serializable
data class HomeHero(
    val label: String,
    val kind: String,
    val itemId: String,
    val title: String,
    val year: Int? = null,
    val jellyfinId: String? = null,
    val seriesId: String? = null,
    val tmdbId: Int? = null,
) {
    fun titleRef(): TitleRoute? = when {
        kind == "episode" && seriesId != null -> TitleRoute("series", seriesId, preferredEpisode = itemId)
        kind != "episode" && jellyfinId != null -> TitleRoute(kind, jellyfinId)
        kind != "episode" && tmdbId != null -> TitleRoute(kind, tmdbId.toString(), discover = true)
        else -> null
    }
}

@Serializable
data class TitleRoute(
    val kind: String,
    val id: String,
    val discover: Boolean = false,
    val preferredEpisode: String? = null,
)

@Serializable
data class DiscoverItem(
    val kind: String,
    val tmdbId: Int,
    val title: String,
    val year: Int? = null,
    val poster: String? = null,
) {
    fun titleRef() = TitleRoute(kind, tmdbId.toString(), discover = true)
}

@Serializable
data class Detail(
    val title: String,
    val jellyfinId: String = "",
    val year: Int? = null,
    val overview: String? = null,
    val runtime: Int? = null,
    val rating: Double? = null,
    val posterRemote: String? = null,
    val backdropRemote: String? = null,
    val tmdbId: Int? = null,
    val inLibrary: Boolean = false,
    val hasFile: Boolean = false,
    val seasons: List<Season> = emptyList(),
    val seriesTarget: SeriesTarget? = null,
)

@Serializable
data class SeriesTarget(val jellyfinId: String, val episodeId: String? = null)

@Serializable
data class Season(val seasonNumber: Int, val episodes: List<Episode> = emptyList())

@Serializable
data class Episode(
    val seasonNumber: Int,
    val episodeNumber: Int,
    val title: String,
    val jellyfinId: String? = null,
    val played: Boolean = false,
)

@Serializable
data class HlsInfo(
    val url: String,
    val playSessionId: String? = null,
    val mediaSourceId: String? = null,
    val tracks: List<ServerTrack> = emptyList(),
)

@Serializable
data class ServerTrack(val index: Int, val type: String, val label: String)

@Serializable
data class PlaybackReport(
    val itemId: String,
    val playSessionId: String? = null,
    val mediaSourceId: String? = null,
    val positionSeconds: Double,
    val durationSeconds: Double,
    val isPaused: Boolean,
    val playMethod: String,
)

@Serializable
data class ReportResult(val linked: Boolean = false)

@Serializable
data class ApiError(val error: String? = null, val code: String? = null, val reason: String? = null)

@Serializable
data class ReleaseQuery(val type: String, val id: Int, val seasonNumber: Int? = null, val limit: Int = 12)

@Serializable
data class Release(
    val guid: String,
    val title: String,
    val indexer: String,
    val indexerId: JsonPrimitive? = null,
    val seeders: Int = 0,
    val match: ReleaseMatch? = null,
)

@Serializable
data class ReleaseMatch(val block: Boolean = false)

@Serializable
data class ReleaseGrab(val type: String, val id: Int, val guid: String, val indexerId: String, val seasonNumber: Int? = null)

data class Video(val id: String, val title: String, val positionMs: Long = 0)

data class WatchQueue(val videos: List<Video>, val index: Int) {
    val video get() = videos[index]
    fun next() = if (index + 1 < videos.size) copy(index = index + 1) else null
}

fun Detail.watchQueue(
    resume: List<ResumeItem>,
    preferredEpisode: String?,
): WatchQueue? {
    val positions = resume.associate { it.id to it.positionMs }
    if (seasons.isEmpty()) {
        if (jellyfinId.isBlank() || !hasFile) return null
        return WatchQueue(listOf(Video(jellyfinId, title, positions[jellyfinId] ?: 0)), 0)
    }
    val episodes = seasons.sortedBy { it.seasonNumber }
        .flatMap { it.episodes.sortedBy { episode -> episode.episodeNumber } }
        .filter { !it.jellyfinId.isNullOrBlank() }
    if (episodes.isEmpty()) return null
    val index = episodes.indexOfFirst { it.jellyfinId == preferredEpisode }.takeIf { it >= 0 }
        ?: resume.firstNotNullOfOrNull { item ->
            episodes.indexOfFirst { it.jellyfinId == item.id }.takeIf { it >= 0 }
        }
        ?: episodes.indexOfFirst { !it.played }.coerceAtLeast(0)
    val videos = episodes.map {
        val id = checkNotNull(it.jellyfinId)
        Video(id, "S${it.seasonNumber}E${it.episodeNumber} · ${it.title}", positions[id] ?: 0)
    }
    return WatchQueue(videos, index)
}
