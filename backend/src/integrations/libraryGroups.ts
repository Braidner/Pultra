export interface LibraryGroups {
  genres: string[];
  animationKind: "anime" | "animation" | null;
}

interface GroupMetadata {
  genres?: string[];
  tags?: string[];
  countries?: string[];
  originalLanguage?: string | null;
}

const genreAliases = new Map<string, string>();
for (const [label, ...aliases] of [
  ["Мультфильм", "animation", "animated", "cartoon", "cartoons", "мультипликация", "анимация", "мультсериал", "мультфильмы", "мультсериалы"],
  ["Анимация для взрослых", "adult animation", "adult animated", "мультфильмы для взрослых"],
  ["Аниме", "anime"],
  ["Боевик", "action"], ["Приключения", "adventure"],
  ["Боевик и приключения", "action & adventure", "боевики и приключения"],
  ["Драма", "drama"], ["Комедия", "comedy"], ["Криминал", "crime"],
  ["Детектив", "mystery"], ["Триллер", "thriller"], ["Ужасы", "horror"],
  ["Фантастика", "sci-fi", "science fiction"], ["Фэнтези", "fantasy", "фентези"],
  ["Фантастика и фэнтези", "sci-fi & fantasy", "science fiction & fantasy"],
  ["Семейный", "family"], ["Детский", "kids", "children"],
  ["Документальный", "documentary"], ["История", "history"],
  ["Мелодрама", "romance"], ["Военный", "war"], ["Вестерн", "western"],
  ["Музыка", "music"], ["Телевизионный фильм", "tv movie"],
  ["Война и политика", "war & politics"], ["Новости", "news"], ["Реалити-шоу", "reality"],
]) {
  for (const alias of [label.toLowerCase(), ...aliases]) genreAliases.set(alias, label);
}

function textKey(value: string): string {
  return value.normalize("NFKC").trim().replace(/\s+/g, " ").toLowerCase();
}

function strings(values: unknown): string[] {
  return Array.isArray(values) ? values.filter((value): value is string => typeof value === "string" && value.trim() !== "") : [];
}

function genreLabel(value: string): string {
  const key = textKey(value);
  return genreAliases.get(key) ?? key.charAt(0).toUpperCase() + key.slice(1);
}

const japan = new Set(["jp", "jpn", "japan", "япония", "日本"]);
const japanese = new Set(["ja", "jpn", "japanese", "японский"]);

// Prefer the library curator's genres, falling back to TMDB's already loaded localized detail.
export function libraryGroups(primary: GroupMetadata, fallback?: GroupMetadata | null): LibraryGroups {
  const primaryGenres = strings(primary.genres);
  const names = primaryGenres.length ? primaryGenres : strings(fallback?.genres);
  const genres = [...new Set(names.map(genreLabel))].sort((a, b) => a.localeCompare(b, "ru"));

  const labels = new Set([...genres, ...strings(primary.tags).map(genreLabel)]);
  if (labels.has("Аниме")) return { genres, animationKind: "anime" };
  if (!labels.has("Мультфильм") && !labels.has("Анимация для взрослых")) return { genres, animationKind: null };

  const fromJapan = [...strings(primary.countries), ...strings(fallback?.countries)]
    .some(place => place.split(/[,;/|]/).some(country => japan.has(textKey(country))));
  const language = primary.originalLanguage || fallback?.originalLanguage || "";
  const japaneseOriginal = japanese.has(textKey(language).split(/[-_]/)[0]);
  return { genres, animationKind: fromJapan || japaneseOriginal ? "anime" : "animation" };
}
