import { useEffect, useState } from "react";
import { Link, useLocation, useNavigate, useParams } from "react-router-dom";
import { ArrowLeft, Film, UserRound } from "lucide-react";
import { apiFetch, posterUrl, type TmdbItem } from "../../lib/api.ts";
import { MediaRail } from "./shared/mediaRails.tsx";
import { media as ms } from "./shared/mediaStyles.ts";
import "./mediaPeople.css";

interface CastMember {
  id: number;
  name: string;
  character: string | null;
  profile: string | null;
}

interface PersonDetail {
  id: number;
  name: string;
  profile: string | null;
  biography: string | null;
  birthday: string | null;
  deathday: string | null;
  placeOfBirth: string | null;
  filmography: (Pick<TmdbItem, "tmdbId" | "kind" | "title" | "poster" | "year"> & { character: string | null })[];
}

function Portrait({ url, large = false, film = false }: { url: string | null; large?: boolean; film?: boolean }) {
  const [failed, setFailed] = useState<string>();
  const src = posterUrl(url, large ? "w780" : "w342");
  return (
    <span className="person-portrait" aria-hidden="true">
      {src && failed !== src ? (
        <img src={src} alt="" loading={large ? "eager" : "lazy"} onError={() => setFailed(src)} />
      ) : film ? <Film /> : <UserRound />}
    </span>
  );
}

export function MediaCast({ kind, id, idType = "tmdb" }: {
  kind: "movie" | "series"; id: number | null; idType?: "tmdb" | "tvdb";
}) {
  const location = useLocation();
  const key = id && id > 0 ? `/api/media/cast/${kind}/${id}?idType=${idType}` : "";
  const [data, setData] = useState<{ key: string; cast: CastMember[] }>();
  useEffect(() => {
    if (!key) return;
    const abort = new AbortController();
    (async () => {
      const response = await apiFetch(key, { signal: abort.signal });
      if (!response.ok) return;
      const result: { cast: CastMember[] } = await response.json();
      if (!abort.signal.aborted && Array.isArray(result.cast)) setData({ key, cast: result.cast });
    })().catch(() => {});
    return () => abort.abort();
  }, [key]);
  if (!data || data.key !== key || !data.cast.length) return null;
  return (
    <MediaRail title="В ролях" className="mt-8">
      {data.cast.map((person) => (
        <Link key={person.id} to={`/media/person/${person.id}`} state={{ from: location.pathname }}
              className="cast-person-link">
          <Portrait url={person.profile} />
          <span className="cast-person-name">{person.name}</span>
          {person.character && <span className="cast-role">{person.character}</span>}
        </Link>
      ))}
    </MediaRail>
  );
}

function formatDate(iso: string | null) {
  if (!iso) return null;
  const date = new Date(iso + "T00:00:00Z");
  return Number.isNaN(date.getTime()) ? null : date.toLocaleDateString("ru-RU", {
    day: "numeric", month: "long", year: "numeric", timeZone: "UTC",
  });
}

export function MediaPersonPage() {
  const { id = "" } = useParams();
  const location = useLocation();
  const nav = useNavigate();
  const [result, setResult] = useState<{ id: string; person?: PersonDetail; error?: string }>();
  const [retry, setRetry] = useState(0);
  const [expandedBio, setExpandedBio] = useState<string>();
  const person = result?.id === id ? result.person : undefined;
  const error = result?.id === id ? result.error : undefined;

  useEffect(() => {
    const abort = new AbortController();
    (async () => {
      if (!/^[1-9]\d*$/.test(id)) throw new Error("Карточка актёра не найдена.");
      const response = await apiFetch(`/api/media/person/${id}`, { signal: abort.signal });
      if (!response.ok) throw new Error(response.status === 404 ? "Карточка актёра не найдена." : "Не удалось загрузить карточку актёра.");
      const person: PersonDetail = await response.json();
      if (!abort.signal.aborted) setResult({ id, person });
    })().catch((problem: unknown) => {
      if (!abort.signal.aborted) setResult({ id, error: problem instanceof Error ? problem.message : "Не удалось загрузить карточку актёра." });
    });
    return () => abort.abort();
  }, [id, retry]);

  const back = () => location.state?.from ? nav(-1) : nav("/media", { replace: true });
  return (
    <div className={ms.page}>
      <div className="person-page">
        <button type="button" className="person-back" onClick={back}><ArrowLeft size={16} />Назад</button>
        {person ? (
          <>
            <header className="person-intro">
              <Portrait url={person.profile} large />
              <div>
                <h1>{person.name}</h1>
                <dl className="person-facts">
                  {formatDate(person.birthday) && <div><dt>Дата рождения</dt><dd>{formatDate(person.birthday)}</dd></div>}
                  {formatDate(person.deathday) && <div><dt>Дата смерти</dt><dd>{formatDate(person.deathday)}</dd></div>}
                  {person.placeOfBirth && <div><dt>Место рождения</dt><dd>{person.placeOfBirth}</dd></div>}
                </dl>
                {person.biography && <section className="person-bio">
                  <h2>Биография</h2>
                  <p id="actor-biography" className={person.biography.length > 450 && expandedBio !== id ? "person-bio-short" : undefined}>
                    {person.biography}
                  </p>
                  {person.biography.length > 450 && (
                    <button type="button" aria-controls="actor-biography" aria-expanded={expandedBio === id}
                            onClick={() => setExpandedBio(expandedBio === id ? undefined : id)}>
                      {expandedBio === id ? "Свернуть" : "Читать полностью"}
                    </button>
                  )}
                </section>}
              </div>
            </header>
            {!!person.filmography.length && (
              <section className="person-credits">
                <h2>Фильмография</h2>
                <div className="person-work-grid">
                  {person.filmography.map((film) => (
                    <Link key={film.kind + film.tmdbId} to={`/media/${film.kind}/${film.tmdbId}`}
                          state={{ from: location.pathname }} className="person-film">
                      <Portrait url={film.poster} film />
                      <strong>{film.title}</strong>
                      <small>{[film.kind === "series" ? "Сериал" : "Фильм", film.year].filter(Boolean).join(" · ")}</small>
                      {film.character && <span>{film.character}</span>}
                    </Link>
                  ))}
                </div>
              </section>
            )}
          </>
        ) : error ? (
          <div role="alert"><p>{error}</p><button type="button" className="person-back" onClick={() => { setResult(undefined); setRetry(n => n + 1); }}>Повторить</button></div>
        ) : <p role="status">Загружаем карточку…</p>}
      </div>
    </div>
  );
}
