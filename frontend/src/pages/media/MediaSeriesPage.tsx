import { MediaCast } from "./MediaPeople.tsx";
// Детальная страница сериала (/media/series/:id) — TMDB/Jellyfin detail: шапка,
// сезоны/эпизоды, встроенный плеер, поиск релизов и rail привязанных раздач.

import { useEffect, useRef, useState } from "react";
import { AlertTriangle, CheckCircle2, FileVideo, Plus, Wrench, X } from "lucide-react";
import { useParams, useNavigate, useLocation, useSearchParams } from "react-router-dom";
import {
  fmtSize,
  ReleasePicker,
  TorrentRailCard,
} from "./shared/mediaShared.tsx";
import {
  DetailHero,
  SimilarRail,
  CardRail,
  tmdbRailCards,
  type DetailPlayer,
  type QueueItem,
} from "./shared/mediaDetail.tsx";
import { MediaDetailPageSkeleton, MediaRail } from "./shared/mediaRails.tsx";
import { cn } from "../../lib/cn.ts";
import { media as ms } from "./shared/mediaStyles.ts";
import {
  getSeriesPageDetail,
  getSeriesDiscoverDetail,
  getMediaTitleDetail,
  addTitle,
  getMediaPlayUrl,
  jellyfinPosterUrl,
  posterUrl,
  getMediaLibrary,
  getDiscoverSimilar,
  getTitleTorrents,
  getTitleTorrentFiles,
  repairSeriesEpisode,
  backdropUrl,
  type DetailEpisode,
  type SeriesPageDetail,
  type MediaData,
  type LibraryItem,
  type RepairTorrentFile,
  type TmdbItem,
  type TorrentRailItem,
} from "@/lib/api.ts";
import { useToast } from "../../components/ui/Toast.tsx";
import { Button } from "../../components/ui/button.tsx";

type AutoplayLocationState = {
  from?: string;
  scrollY?: number;
  mediaReturn?: boolean;
  autoplay?: boolean;
  autoplayItemId?: string;
  autoplayTitle?: string;
} | null;
const fmtAir = (iso: string | null) =>
  iso ? new Date(iso).toLocaleDateString("ru-RU") : "";

// Относительная дата выхода: «сегодня/завтра/вчера/через N дн/дата».
function relAir(iso: string | null): string {
  if (!iso) return "";
  const t = new Date(iso).getTime();
  if (Number.isNaN(t)) return "";
  const diff = Math.round((t - Date.now()) / 86_400_000);
  if (diff === 0) return "сегодня";
  if (diff === 1) return "завтра";
  if (diff === -1) return "вчера";
  if (diff > 1 && diff <= 21) return `через ${diff} дн`;
  return new Date(iso).toLocaleDateString("ru-RU");
}
const isAired = (iso: string | null) =>
  Boolean(iso && new Date(iso).getTime() < Date.now());

type RepairTarget = {
  episode: DetailEpisode;
};

function shortHash(hash: string): string {
  return hash.slice(0, 7);
}

function RepairDrawer({
  target,
  torrents,
  files,
  selectedHash,
  selectedFileIndex,
  loadingFiles,
  busy,
  onClose,
  onSelectTorrent,
  onSelectFile,
  onConfirm,
}: {
  target: RepairTarget;
  torrents: TorrentRailItem[];
  files: RepairTorrentFile[];
  selectedHash: string | null;
  selectedFileIndex: number | null;
  loadingFiles: boolean;
  busy: boolean;
  onClose: () => void;
  onSelectTorrent: (hash: string) => void;
  onSelectFile: (index: number) => void;
  onConfirm: () => void;
}) {
  const videoFiles = files.filter((file) => file.isVideo);
  const selectedFile = videoFiles.find((file) => file.index === selectedFileIndex) ?? null;
  const episodeCode = `S${String(target.episode.seasonNumber).padStart(2, "0")}E${String(target.episode.episodeNumber).padStart(2, "0")}`;

  return (
    <div className="fixed inset-0 z-[80] flex items-end justify-center bg-black/55 px-3 py-4 backdrop-blur-sm md:items-center">
      <section className="w-full max-w-4xl overflow-hidden rounded-[16px] border border-white/[0.10] bg-[#101014]/95 shadow-[0_28px_90px_rgba(0,0,0,0.55)]">
        <header className="flex items-center justify-between gap-3 border-b border-white/[0.08] px-4 py-3">
          <div className="min-w-0">
            <div className="flex items-center gap-2 font-mono text-2xs uppercase tracking-4 text-accent">
              <Wrench className="size-3.5" />
              Repair episode
            </div>
            <h3 className="mt-1 truncate text-sm font-semibold text-white">
              {episodeCode} · {target.episode.title}
            </h3>
          </div>
          <Button variant="ghost" size="icon-sm" title="Закрыть" onClick={onClose}>
            <X className="size-4" />
          </Button>
        </header>

        <div className="grid min-h-[360px] grid-cols-1 md:grid-cols-[280px_minmax(0,1fr)]">
          <div className="border-b border-white/[0.08] bg-white/[0.025] p-3 md:border-b-0 md:border-r">
            <div className="mb-2 font-mono text-2xs uppercase tracking-4 text-muted">Раздачи</div>
            <div className="space-y-2">
              {torrents.length === 0 ? (
                <div className="rounded-[10px] border border-white/[0.08] bg-black/20 p-3 text-xs text-muted">
                  Нет привязанных раздач для этого тайтла.
                </div>
              ) : torrents.map((torrent) => (
                <button
                  key={torrent.infohash}
                  type="button"
                  className={cn(
                    "block w-full rounded-[10px] border p-3 text-left transition-colors",
                    selectedHash === torrent.infohash
                      ? "border-accent/65 bg-accent/14 text-white"
                      : "border-white/[0.08] bg-black/18 text-white/78 hover:border-white/[0.16] hover:bg-white/[0.045]",
                  )}
                  onClick={() => onSelectTorrent(torrent.infohash)}
                >
                  <span className="line-clamp-2 text-xs font-semibold">{torrent.releaseTitle}</span>
                  <span className="mt-2 block font-mono text-2xs text-muted">
                    {shortHash(torrent.infohash)} · {torrent.size ? fmtSize(torrent.size) : "размер неизвестен"} · {torrent.progress}%
                  </span>
                </button>
              ))}
            </div>
          </div>

          <div className="flex min-h-0 flex-col p-3">
            <div className="mb-2 flex items-center justify-between gap-3">
              <div className="font-mono text-2xs uppercase tracking-4 text-muted">Файлы</div>
              {selectedFile?.warning ? (
                <span className="inline-flex items-center gap-1 rounded-full bg-[#ffb84d]/12 px-2 py-1 font-mono text-2xs text-[#ffd9a3]">
                  <AlertTriangle className="size-3" />
                  нужна проверка
                </span>
              ) : null}
            </div>
            <div className="max-h-[360px] flex-1 space-y-2 overflow-y-auto pr-1">
              {!selectedHash ? (
                <div className="rounded-[10px] border border-white/[0.08] bg-black/20 p-3 text-xs text-muted">
                  Выбери раздачу слева.
                </div>
              ) : loadingFiles ? (
                <div className="rounded-[10px] border border-white/[0.08] bg-black/20 p-3 text-xs text-muted">
                  Загружаем файлы...
                </div>
              ) : videoFiles.length === 0 ? (
                <div className="rounded-[10px] border border-white/[0.08] bg-black/20 p-3 text-xs text-muted">
                  Видео-файлы не найдены.
                </div>
              ) : videoFiles.map((file) => (
                <button
                  key={file.index}
                  type="button"
                  className={cn(
                    "flex w-full items-start gap-3 rounded-[10px] border p-3 text-left transition-colors",
                    selectedFileIndex === file.index
                      ? "border-accent/65 bg-accent/14 text-white"
                      : "border-white/[0.08] bg-black/18 text-white/78 hover:border-white/[0.16] hover:bg-white/[0.045]",
                  )}
                  onClick={() => onSelectFile(file.index)}
                >
                  <FileVideo className="mt-0.5 size-4 flex-none text-accent" />
                  <span className="min-w-0 flex-1">
                    <span className="block break-words text-xs font-semibold">{file.name}</span>
                    <span className="mt-1 block font-mono text-2xs text-muted">
                      {fmtSize(file.size)} · {Math.round(file.progress * 100)}% · index {file.index}
                    </span>
                    {file.warning ? (
                      <span className="mt-2 inline-flex rounded-full bg-[#ffb84d]/12 px-2 py-0.5 font-mono text-2xs text-[#ffd9a3]">
                        {file.warning}
                      </span>
                    ) : null}
                  </span>
                </button>
              ))}
            </div>

            <div className="mt-3 flex justify-end border-t border-white/[0.08] pt-3">
              <Button
                className="rounded-[10px] bg-accent text-white hover:bg-accent/90"
                disabled={!selectedHash || selectedFileIndex == null || busy}
                onClick={onConfirm}
              >
                <Wrench className="size-4" />
                {busy ? "Чиним" : "Привязать"}
              </Button>
            </div>
          </div>
        </div>
      </section>
    </div>
  );
}

export function MediaSeriesPage({
  media,
  onMediaUpdate,
  source = "tmdb",
}: {
  media: MediaData;
  onMediaUpdate: () => void;
  source?: "tmdb" | "jellyfin" | "discover";
}) {
  const { id = "" } = useParams();
  const nav = useNavigate();
  const location = useLocation();
  const [searchParams] = useSearchParams();
  const toast = useToast();
  const [d, setD] = useState<SeriesPageDetail | null | "loading">("loading");
  const [library, setLibrary] = useState<LibraryItem[]>([]);
  const [player, setPlayer] = useState<DetailPlayer>(null);
  const [activeEpisodeId, setActiveEpisodeId] = useState<string | null>(null);
  const [busy, setBusy] = useState<string | null>(null);
  const [act, setAct] = useState<string | null>(null);
  const [pickerSeason] = useState<number | null>(null);
  const [showAllPicker, setShowAllPicker] = useState(false);
  const [queuedInLibrary, setQueuedInLibrary] = useState(false);
  const [titleTorrents, setTitleTorrents] = useState<TorrentRailItem[]>([]);
  const [repairTarget, setRepairTarget] = useState<RepairTarget | null>(null);
  const [repairHash, setRepairHash] = useState<string | null>(null);
  const [repairFiles, setRepairFiles] = useState<RepairTorrentFile[]>([]);
  const [repairFileIndex, setRepairFileIndex] = useState<number | null>(null);
  const [repairLoading, setRepairLoading] = useState(false);
  const [repairBusy, setRepairBusy] = useState(false);
  const autoplayConsumedRef = useRef<string | null>(null);
  const locationState = location.state as AutoplayLocationState;
  const backTarget = locationState?.from ?? (source === "discover" ? "/media/discover" : "/media");
  const goBack = () => {
    if (locationState?.mediaReturn || locationState?.from) {
      nav(-1);
      return;
    }
    nav(backTarget, { replace: true });
  };

  // Основной маршрут использует TMDB id; legacy routes оставлены для старых ссылок.
  const fetchDetail = () =>
    source === "jellyfin"
      ? getSeriesPageDetail(id)
      : source === "discover"
        ? getSeriesDiscoverDetail(Number(id), { idType: "tvdb" })
        : getMediaTitleDetail("series", Number(id), { idType: "auto" });
  const reloadDetail = () => fetchDetail().then((r) => setD(r));

  useEffect(() => {
    setD("loading");
    setQueuedInLibrary(false);
    reloadDetail();
    getMediaLibrary().then(setLibrary);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [id, source]);

  useEffect(() => {
    if (source === "jellyfin" || d === "loading" || !d?.tmdbId) return;
    const routeId = Number(id);
    if (!Number.isFinite(routeId) || routeId === d.tmdbId) return;
    nav(`/media/series/${d.tmdbId}${location.search}`, {
      replace: true,
      state: location.state,
    });
  }, [d, id, location.search, location.state, nav, source]);

  const play = async (jellyfinId: string, title: string, resumePosition = 0) => {
    let playInfo = null;
    try {
      setBusy(jellyfinId);
      playInfo = await getMediaPlayUrl(jellyfinId);
    } finally {
      setBusy(null);
    }
    if (playInfo) {
      if (playInfo.reason === "jellyfin_auth_required") {
        toast.error("Jellyfin не принял учётку для сохранения прогресса. Перелогинься или обнови пароль в настройках.");
      }
      setPlayer({
        itemId: jellyfinId,
        url: playInfo.url,
        nativeUrl: playInfo.nativeUrl,
        resumePosition,
        title,
        playSessionId: playInfo.playSessionId,
        mediaSourceId: playInfo.mediaSourceId,
      });
      setActiveEpisodeId(jellyfinId);
    } else {
      toast.error("Не удалось запустить воспроизведение");
    }
  };

  // TMDB-похожие для сериала. Основной путь теперь всегда работает по TMDB id.
  const [tmdbSimilar, setTmdbSimilar] = useState<TmdbItem[]>([]);
  const detTvdbId = d && d !== "loading" ? d.tvdbId : null;
  const detTmdbId = d && d !== "loading" ? d.tmdbId : null;
  const refreshTitleTorrents = () => {
    if (detTmdbId == null) {
      setTitleTorrents([]);
      return;
    }
    getTitleTorrents("series", detTmdbId).then(setTitleTorrents);
  };
  useEffect(() => {
    if (!media.tmdb || (detTmdbId == null && detTvdbId == null)) {
      setTmdbSimilar([]);
      return;
    }
    if (detTmdbId != null) getDiscoverSimilar("series", detTmdbId).then(setTmdbSimilar);
    else if (detTvdbId != null) getDiscoverSimilar("series", detTvdbId, "tvdb").then(setTmdbSimilar);
  }, [media.tmdb, detTmdbId, detTvdbId]);

  useEffect(() => {
    refreshTitleTorrents();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [detTmdbId]);

  const openRepair = (episode: DetailEpisode) => {
    setRepairTarget({ episode });
    const firstHash = titleTorrents[0]?.infohash ?? null;
    setRepairHash(firstHash);
    setRepairFileIndex(null);
    setRepairFiles([]);
    if (detTmdbId != null && firstHash) {
      setRepairLoading(true);
      getTitleTorrentFiles("series", detTmdbId, firstHash)
        .then((files) => {
          setRepairFiles(files);
          setRepairFileIndex(files.find((file) => file.isVideo)?.index ?? null);
        })
        .finally(() => setRepairLoading(false));
    }
  };

  const selectRepairTorrent = (hash: string) => {
    setRepairHash(hash);
    setRepairFileIndex(null);
    setRepairFiles([]);
    if (detTmdbId == null) return;
    setRepairLoading(true);
    getTitleTorrentFiles("series", detTmdbId, hash)
      .then((files) => {
        setRepairFiles(files);
        setRepairFileIndex(files.find((file) => file.isVideo)?.index ?? null);
      })
      .finally(() => setRepairLoading(false));
  };

  const confirmRepair = async () => {
    if (!repairTarget || !repairHash || repairFileIndex == null || detTmdbId == null) return;
    try {
      setRepairBusy(true);
      await repairSeriesEpisode({
        tmdbId: detTmdbId,
        hash: repairHash,
        fileIndex: repairFileIndex,
        seasonNumber: repairTarget.episode.seasonNumber,
        episodeNumber: repairTarget.episode.episodeNumber,
      });
      toast.success("Эпизод привязан. Jellyfin сканирует библиотеку.");
      setRepairTarget(null);
      setRepairHash(null);
      setRepairFileIndex(null);
      setRepairFiles([]);
      refreshTitleTorrents();
      setD("loading");
      window.setTimeout(() => {
        reloadDetail();
      }, 1_500);
    } catch (e) {
      toast.error(e instanceof Error ? e.message : "Не удалось выполнить repair");
    } finally {
      setRepairBusy(false);
    }
  };

  const openTmdb = (it: TmdbItem) => {
    nav(`/media/${it.kind === "movie" ? "movie" : "series"}/${it.tmdbId}`);
  };

  useEffect(() => {
    const state = location.state as AutoplayLocationState;
    const shouldAutoplay =
      state?.autoplay || searchParams.get("autoplay") === "1";
    if (d === "loading" || !d || !shouldAutoplay) return;

    const requestedId = searchParams.get("play") ?? state?.autoplayItemId;
    const playable = d.seasons
      .flatMap((season) =>
        season.episodes
          .filter((ep) => ep.jellyfinId)
          .map((ep) => ({
            jellyfinId: ep.jellyfinId as string,
            title: `${d.title} — S${ep.seasonNumber}E${ep.episodeNumber} ${ep.title}`,
            seasonNumber: ep.seasonNumber,
            episodeNumber: ep.episodeNumber ?? 0,
            played: ep.played,
          })),
      )
      .sort(
        (a, b) =>
          a.seasonNumber - b.seasonNumber ||
          a.episodeNumber - b.episodeNumber,
      );
    const target =
      (requestedId
        ? playable.find((ep) => ep.jellyfinId === requestedId)
        : null) ??
      playable.find((ep) => !ep.played) ??
      playable[0];
    if (!target) return;

    const key = `${source}:${id}:${target.jellyfinId}`;
    if (autoplayConsumedRef.current === key) return;
    autoplayConsumedRef.current = key;

    const position = Number(searchParams.get("resume"));
    const resumePosition = requestedId === target.jellyfinId && Number.isFinite(position) && position > 0 ? position : 0;
    void play(target.jellyfinId, searchParams.get("title") ?? state?.autoplayTitle ?? target.title, resumePosition);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [d, id, location.state, searchParams, source]);

  if (d === "loading")
    return (
      <div className={ms.page}>
        <MediaDetailPageSkeleton rows={3} />
      </div>
    );
  if (!d)
    return (
      <div className={ms.page}>
        <div className={cn(ms.empty, "mt-10")}>
          Не удалось загрузить сериал.
        </div>
      </div>
    );

  const det = d;

  const episodeQueue: QueueItem[] = det.seasons
    .flatMap((season) =>
      season.episodes
        .filter((ep) => ep.jellyfinId)
        .map((ep) => ({
          jellyfinId: ep.jellyfinId as string,
          title: `${det.title} — S${ep.seasonNumber}E${ep.episodeNumber} ${ep.title}`,
          seasonNumber: ep.seasonNumber,
          episodeNumber: ep.episodeNumber ?? 0,
        })),
    )
    .sort(
      (a, b) =>
        a.seasonNumber - b.seasonNumber ||
        a.episodeNumber - b.episodeNumber,
    )
    .map(({ jellyfinId, title }) => ({ jellyfinId, title }));
  const playableEpisodes = det.seasons
    .flatMap((season) =>
      season.episodes
        .filter((ep) => ep.jellyfinId)
        .map((ep) => ({
          jellyfinId: ep.jellyfinId as string,
          title: `${det.title} — S${ep.seasonNumber}E${ep.episodeNumber} ${ep.title}`,
          label: `S${ep.seasonNumber}E${ep.episodeNumber}`,
          seasonNumber: ep.seasonNumber,
          episodeNumber: ep.episodeNumber ?? 0,
          played: ep.played,
        })),
    )
    .sort(
      (a, b) =>
        a.seasonNumber - b.seasonNumber ||
        a.episodeNumber - b.episodeNumber,
    );
  const firstUnplayedEpisode = playableEpisodes.find((ep) => !ep.played);
  const watchTarget = firstUnplayedEpisode ?? playableEpisodes[0] ?? null;
  const hasStartedWatching = playableEpisodes.some((ep) => ep.played);
  const watchLabel = watchTarget
    ? firstUnplayedEpisode
      ? hasStartedWatching
        ? `Продолжить с ${watchTarget.label}`
        : `Смотреть с ${watchTarget.label}`
      : "Смотреть с начала"
    : "Смотреть";
  const activeIndex = activeEpisodeId
    ? episodeQueue.findIndex((item) => item.jellyfinId === activeEpisodeId)
    : -1;
  const previousItem = activeIndex > 0 ? episodeQueue[activeIndex - 1] : null;
  const nextItem =
    activeIndex >= 0 ? (episodeQueue[activeIndex + 1] ?? null) : null;
  const tmdbId = det.tmdbId;

  const addToLib = async () => {
    if (tmdbId == null) return;
    let ok = false;
    try {
      setAct("add");
      ok = await addTitle("series", tmdbId);
    } finally {
      setAct(null);
    }
    if (ok) {
      toast.success(`«${det.title}» добавлен в библиотеку — ищем релиз`);
      setShowAllPicker(true);
      onMediaUpdate();
      fetchDetail().then(setD);
    } else toast.error("Не удалось добавить в библиотеку");
  };

  // Похожие — из библиотеки по жанрам
  const similarItems = library
    .filter((x) => x.id !== id && x.type === "Series")
    .slice(0, 8);
  const inLibrary = det.inLibrary || Boolean(det.jellyfinId);
  const libraryState = inLibrary || queuedInLibrary || titleTorrents.length > 0;

  const posterSrc = det.posterRemote
    ? posterUrl(det.posterRemote)
    : det.jellyfinId
      ? jellyfinPosterUrl(det.jellyfinId)
      : undefined;
  const backdropSrc = det.backdropRemote
    && !det.jellyfinId
    ? backdropUrl(det.backdropRemote)
    : undefined;

  return (
    <div>
      <div className={ms.page}>
        <DetailHero
          kindLabel="СЕРИАЛ"
          title={det.title}
          jellyfinId={det.jellyfinId}
          backdropSrc={backdropSrc}
          posterSrc={posterSrc}
          player={player}
          overview={det.overview}
          year={det.year}
          runtimeLabel={det.runtime ? `${det.runtime} мин / эп.` : null}
          rating={det.rating}
          genres={det.genres}
          actions={
            <>
              {watchTarget && (
                <Button
                  className={ms.playButton}
                  loading={busy === watchTarget.jellyfinId}
                  title={watchTarget?.title}
                  onClick={() => play(watchTarget.jellyfinId, watchTarget.title)}
                >
                  <svg
                    width="16"
                    height="16"
                    viewBox="0 0 24 24"
                    fill="currentColor"
                  >
                    <polygon points="6,3 21,12 6,21" />
                  </svg>
                  {watchLabel}
                </Button>
              )}
              {!libraryState && tmdbId != null && (
                <Button
                  className={ms.playButton}
                  loading={act === "add"}
                  loadingLabel="Добавляем"
                  onClick={addToLib}
                >
                  <Plus className="size-4" strokeWidth={2.3} />
                  В библиотеку
                </Button>
              )}
              {libraryState && (
                <Button
                  className={ms.heroGhostBtn}
                  type="button"
                  title={queuedInLibrary && !inLibrary ? "Релиз отправлен на загрузку" : "Тайтл уже в медиатеке"}
                  autoLoading={false}
                >
                  <CheckCircle2 className="size-4 text-accent" strokeWidth={2.1} />
                  В библиотеке
                </Button>
              )}
              {tmdbId != null && (
                <Button
                  className={ms.heroGhostBtn}
                  title="Поиск всех раздач сериала (включая мультисезонные паки)"
                  onClick={() => setShowAllPicker((v) => !v)}
                >
                  {showAllPicker ? "Скрыть поиск" : "Найти"}
                </Button>
              )}
            </>
          }
          previousItem={previousItem}
          nextItem={nextItem}
          onBack={goBack}
          onQueueClick={() => setShowAllPicker((v) => !v)}
          onPlayQueueItem={(item) => play(item.jellyfinId, item.title)}
          onClosePlayer={() => {
            setPlayer(null);
            setActiveEpisodeId(null);
          }}
        />
      </div>
      {showAllPicker && tmdbId != null && (
        <div style={{ marginTop: 16 }}>
          <ReleasePicker
            params={{ type: "series", id: tmdbId }}
            showSeasonSelect
            downloads={media.downloads}
            fallbackPosterSrc={posterSrc}
            onGrabbed={() => {
              setQueuedInLibrary(true);
              onMediaUpdate();
              refreshTitleTorrents();
              window.setTimeout(refreshTitleTorrents, 2_000);
            }}
          />
        </div>
      )}

      <MediaCast kind="series" id={det.tmdbId ?? det.tvdbId} idType={det.tmdbId ? "tmdb" : "tvdb"} />
      {titleTorrents.length > 0 && (
        <MediaRail title="Скачанные раздачи" countLabel={String(titleTorrents.length)} className="mb-10 mt-6">
          {titleTorrents.map((it) => (
            <TorrentRailCard key={it.infohash} item={it} />
          ))}
        </MediaRail>
      )}

      {/* Season rails */}
      {det.seasons.length === 0 ? (
        <div className={cn(ms.empty, "mt-6")}>Эпизоды не найдены.</div>
      ) : (
        <div className="mb-10 space-y-8" style={{ marginTop: 24 }}>
          {det.seasons.map((s) => {
            if (s.seasonNumber === 0) {
              return null
            }
            const pickerOn = pickerSeason === s.seasonNumber;
            const label =
              s.seasonNumber === 0
                ? "Спецвыпуски"
                : `Сезон ${s.seasonNumber}`;
            return (
              <div key={s.seasonNumber}>
                <MediaRail title={label} countLabel={`${s.fileCount}/${s.totalCount}`} className="mt-0">
                      {s.episodes.map((ep) => {
                        const missed = !ep.hasFile && isAired(ep.airDate);
                        const episodeImage = ep.jellyfinId
                          ? jellyfinPosterUrl(ep.jellyfinId)
                          : ep.stillRemote
                            ? posterUrl(ep.stillRemote, "w342")
                            : null;
                        const playableId = ep.jellyfinId;
                        return (
                      <article
                        key={`${ep.seasonNumber}-${ep.episodeNumber}`}
                        aria-label={`S${String(ep.seasonNumber).padStart(2, "0")}E${String(ep.episodeNumber ?? 0).padStart(2, "0")} ${ep.title}${ep.played ? " — просмотрено" : ""}`}
                        className={cn(
                          "group relative flex h-[150px] w-[280px] flex-none overflow-hidden rounded-[12px] border border-white/[0.08] bg-white/[0.035] text-left transition-all hover:-translate-y-0.5 hover:border-white/[0.14] hover:bg-white/[0.055]",
                          ep.played && "border-accent/20",
                        )}
                      >
                        {episodeImage ? (
                          <img
                            className={cn(
                              "absolute inset-0 z-0 size-full object-cover transition-all duration-700 ease-out group-hover:scale-[1.04]",
                              ep.played ? "opacity-35 saturate-50" : "opacity-55",
                            )}
                            src={episodeImage}
                            alt=""
                            loading="lazy"
                            onError={(e) => {
                              (e.currentTarget as HTMLImageElement).style.display = "none";
                            }}
                          />
                        ) : (
                          <span className="absolute inset-0 z-0 bg-groove" />
                        )}
                        <div className="absolute inset-0 z-[1] bg-[linear-gradient(to_top,rgba(0,0,0,0.82)_0%,rgba(0,0,0,0.50)_54%,rgba(0,0,0,0.20)_100%),linear-gradient(to_right,rgba(0,0,0,0.72)_0%,rgba(0,0,0,0.22)_70%,transparent_100%)]" />
                        <div className="relative z-[2] flex min-w-0 flex-1 flex-col gap-2 p-3">
                          <div className="flex items-center justify-between gap-2">
                                <span className="font-mono text-2xs uppercase tracking-2 text-white/62">
                                  S{String(ep.seasonNumber).padStart(2, "0")}E{String(ep.episodeNumber ?? 0).padStart(2, "0")}
                                </span>
                            {ep.played ? (
                              <span className="inline-flex items-center gap-1 whitespace-nowrap rounded-full bg-accent/18 px-2 py-0.5 font-mono text-2xs font-semibold text-white">
                                <CheckCircle2 className="size-3 text-accent" aria-hidden="true" />
                                Просмотрено
                              </span>
                            ) : (
                              <span
                                className={cn(
                                  "whitespace-nowrap rounded-full px-2 py-0.5 font-mono text-2xs",
                                  ep.hasFile
                                    ? "bg-white/[0.12] text-white"
                                    : missed
                                      ? "bg-black/45 text-bad"
                                      : "bg-black/45 text-white/58",
                                )}
                              >
                                {ep.hasFile ? "есть" : missed ? "пропущено" : "нет файла"}
                              </span>
                            )}
                          </div>
                          <div className="line-clamp-2 text-row font-semibold text-white" title={ep.title}>
                            {ep.title}
                          </div>
                          <div className="mt-auto flex items-center justify-between gap-2">
                                <span className="truncate font-mono text-2xs text-white/58" title={fmtAir(ep.airDate)}>
                                  {relAir(ep.airDate)}
                                </span>
                            {playableId ? (
                              <button
                                className="grid h-8 w-8 flex-none place-items-center rounded-full border border-white/[0.18] bg-black/25 text-white/78 backdrop-blur-md transition-all hover:border-transparent hover:bg-[var(--epa,var(--accent))] hover:text-white disabled:cursor-not-allowed disabled:opacity-35"
                                title="Воспроизвести"
                                disabled={busy === playableId}
                                onClick={() =>
                                  play(
                                    playableId,
                                    `${det.title} — S${ep.seasonNumber}E${ep.episodeNumber} ${ep.title}`,
                                  )
                                }
                              >
                                <svg width="12" height="12" viewBox="0 0 24 24" fill="currentColor">
                                  <polygon points="6,3 21,12 6,21" />
                                </svg>
                              </button>
                            ) : (
                              <button
                                className="grid h-8 w-8 flex-none place-items-center rounded-full border border-white/[0.18] bg-black/25 text-white/78 backdrop-blur-md transition-all hover:border-accent/70 hover:bg-accent/20 hover:text-white disabled:cursor-not-allowed disabled:opacity-35"
                                title={titleTorrents.length > 0 ? "Repair: выбрать файл из раздачи" : "Нет привязанных раздач"}
                                disabled={titleTorrents.length === 0}
                                onClick={() => openRepair(ep)}
                              >
                                <Wrench className="size-3.5" />
                              </button>
                            )}
                          </div>
                        </div>
                      </article>
                    );
                  })}
                </MediaRail>

                {pickerOn && tmdbId != null && (
                  <div className="mx-7 mt-4 md:mx-10">
                    <ReleasePicker
                      params={{
                        type: "series",
                        id: tmdbId,
                        seasonNumber: s.seasonNumber,
                      }}
                      downloads={media.downloads}
                      fallbackPosterSrc={posterSrc}
                      onGrabbed={() => {
                        setQueuedInLibrary(true);
                        onMediaUpdate();
                        refreshTitleTorrents();
                        window.setTimeout(refreshTitleTorrents, 2_000);
                      }}
                    />
                  </div>
                )}
              </div>
            );
          })}
        </div>
      )}
      {tmdbSimilar.length > 0 ? (
        <CardRail label="ПОХОЖИЕ" cards={tmdbRailCards(tmdbSimilar, openTmdb)} />
      ) : (
        <SimilarRail items={similarItems} />
      )}

      {repairTarget && (
        <RepairDrawer
          target={repairTarget}
          torrents={titleTorrents}
          files={repairFiles}
          selectedHash={repairHash}
          selectedFileIndex={repairFileIndex}
          loadingFiles={repairLoading}
          busy={repairBusy}
          onClose={() => setRepairTarget(null)}
          onSelectTorrent={selectRepairTorrent}
          onSelectFile={setRepairFileIndex}
          onConfirm={confirmRepair}
        />
      )}

    </div>
  );
}
