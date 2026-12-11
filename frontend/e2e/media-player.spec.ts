import { expect, test, type Page } from "@playwright/test";

const seriesDetail = {
  jellyfinId: "series-1",
  title: "Тестовый сериал",
  year: 2026,
  overview: "Описание сериала",
  genres: ["Драма"],
  network: null,
  status: "Returning Series",
  runtime: 25,
  rating: 8.2,
  posterRemote: null,
  backdropRemote: null,
  tmdbId: 101,
  tvdbId: 202,
  inLibrary: true,
  seasons: [
    {
      seasonNumber: 1,
      fileCount: 2,
      totalCount: 2,
      monitored: false,
      episodes: [
        {
          seasonNumber: 1,
          episodeNumber: 1,
          title: "Первая серия",
          airDate: "2026-07-01",
          hasFile: true,
          quality: "1080p",
          size: 1_000,
          stillRemote: null,
          jellyfinId: "episode-1",
          played: false,
        },
        {
          seasonNumber: 1,
          episodeNumber: 2,
          title: "Вторая серия",
          airDate: "2026-07-08",
          hasFile: true,
          quality: "1080p",
          size: 1_000,
          stillRemote: null,
          jellyfinId: "episode-2",
          played: false,
        },
      ],
    },
  ],
};

async function mockAuthenticatedMedia(
  page: Page,
  resumeAfterDetail: boolean,
  detail = seriesDetail,
  role: "media" | "admin" = "media",
) {
  let detailOpened = false;

  await page.addInitScript(() => {
    window.localStorage.setItem("mc-auth-token", "test-token");
  });
  await page.route("**/healthz", (route) =>
    route.fulfill({ contentType: "application/json", body: JSON.stringify({ ok: true }) }),
  );
  await page.route("**/api/**", async (route) => {
    const url = new URL(route.request().url());
    const path = url.pathname;
    const json = (body: unknown, status = 200) =>
      route.fulfill({ status, contentType: "application/json", body: JSON.stringify(body) });

    if (path === "/api/auth/me") {
      return json({ id: "user-1", username: "viewer", role });
    }
    if (path === "/api/version") return json({ version: "test" });
    if (path === "/api/media") {
      return json({ configured: true, torrserver: false, tmdb: false, nowPlaying: [], downloads: [] });
    }
    if (path === "/api/media/library") {
      return json([
        {
          id: "series-1",
          name: "Тестовый сериал",
          type: "Series",
          year: 2026,
          rating: 8.2,
          tmdbId: 101,
          tvdbId: 202,
          childCount: 1,
          played: false,
          unplayed: 2,
        },
      ]);
    }
    if (path === "/api/media/detail/series/series-1" || path === "/api/media/title/series/101") {
      detailOpened = true;
      return json(detail);
    }
    if (path === "/api/media/continue") {
      return json(
        resumeAfterDetail && detailOpened
          ? [
              {
                id: "episode-1",
                title: "Тестовый сериал — Первая серия",
                kind: "episode",
                positionPct: 37,
                year: 2026,
                seriesId: "series-1",
              },
            ]
          : [],
      );
    }
    if (path === "/api/media/home") return json({ hero: null });
    if (path === "/api/media/play/episode-1") {
      return json({
        url: "/api/media/jellyfin/test-stream.m3u8",
        playSessionId: "play-session-1",
        mediaSourceId: "episode-1",
        linked: true,
      });
    }
    if (path === "/api/media/discover/rails") {
      return json({ configured: false, hero: null, genres: { movie: [], series: [] }, rails: [] });
    }
    if (path === "/api/media/quota") {
      return json({
        configured: false,
        userId: "user-1",
        periods: [],
        available: null,
        blockingPeriod: null,
        updatedAt: "2026-07-30T12:00:00.000Z",
      });
    }
    if (
      path === "/api/media/torrent-rail" ||
      path === "/api/media/pending-titles" ||
      path === "/api/media/statuses" ||
      path === "/api/media/preferences" ||
      path === "/api/tasks" ||
      path === "/api/hermes/log" ||
      path === "/api/hermes/tasks" ||
      path === "/api/settings/users" ||
      path === "/api/settings/jellyfin-users" ||
      path === "/api/settings/services"
    ) {
      return json([]);
    }
    if (path === "/api/docker/containers") return json({ configured: false, containers: [] });
    if (path === "/api/adguard") return json({ configured: false });
    if (path === "/api/settings/env") return json({ groups: [] });
    if (path === "/api/poster-cache/status") return json({ configured: false, sources: {} });
    return json({ configured: false });
  });
}

test("opens Media and its tabs from every main section without reloading", async ({ page }) => {
  await mockAuthenticatedMedia(page, false, seriesDetail, "admin");
  await page.goto("/");
  const documentTimeOrigin = await page.evaluate(() => performance.timeOrigin);

  for (const [section, path] of [
    ["Обзор", "/"],
    ["Музыка", "/music"],
    ["Настройки", "/settings"],
    ["Система", "/system"],
  ]) {
    await page.getByRole("link", { name: section, exact: true }).click();
    await expect(page).toHaveURL(new URL(path, page.url()).href);
    await page.getByRole("link", { name: "Медиа", exact: true }).click();
    await expect(page.locator("#media-page").getByText("Тестовый сериал").last()).toBeVisible();
    await page.getByRole("tab", { name: "Дискавери" }).click();
    await expect(page).toHaveURL(/\/media\/discover$/);
    await expect(page.getByText("СЕРИАЛЫ В БИБЛИОТЕКЕ", { exact: true })).toBeVisible();
    await page.goBack();
    await expect(page.locator("#media-page").getByText("Тестовый сериал").last()).toBeVisible();
    expect(await page.evaluate(() => performance.timeOrigin)).toBe(documentTimeOrigin);
  }
});

test("recovers from a missing Media chunk after a deployment", async ({ page }) => {
  await mockAuthenticatedMedia(page, false, seriesDetail, "admin");
  // The original document references an old entry point. The reloaded
  // document gets the current build and a different URL for the Media chunk.
  await page.route(/\/OverviewPage(?:\.tsx|-[^/]+\.js)(?:\?|$)/, (route) =>
    route.fulfill({ contentType: "application/javascript", body: "export const OverviewPage = () => null;" }));
  await page.route((url) => url.pathname === "/", async (route) => {
    const response = await route.fetch();
    const body = (await response.text()).replace(
      /src="(\/(?:src|assets)\/)((?:main\.tsx|index-[^"]+\.js))"/,
      'src="$1previous-$2"',
    );
    await route.fulfill({ body, contentType: "text/html" });
  });
  await page.route(/\/(?:src\/previous-(?:main|App)\.tsx|assets\/previous-index-[^/]+\.js)$/, async (route) => {
    const url = route.request().url().replace("/previous-", "/");
    const response = await route.fetch({ url });
    const body = (await response.text())
      .replace('/src/App.tsx"', '/src/previous-App.tsx"')
      .replace(/MediaRoutes(?=\.tsx|-[\w-]+\.js)/g, "OldMediaRoutes");
    await route.fulfill({ body, contentType: "application/javascript" });
  });
  let missingChunk = false;
  await page.route(/\/OldMediaRoutes(?:\.tsx|-[^/]+\.js)(?:\?|$)/, (route) => {
    missingChunk = true;
    return route.fulfill({ status: 404, body: "Old build asset removed" });
  });
  await page.goto("/");
  await page.getByRole("link", { name: "Медиа", exact: true }).click();
  await expect(page.locator("#media-page").getByText("Тестовый сериал").last()).toBeVisible({ timeout: 15_000 });
  expect(missingChunk).toBe(true);
});

test("keeps navigation accessible if the Media chunk is still missing after retry", async ({ page }) => {
  await mockAuthenticatedMedia(page, false, seriesDetail, "admin");
  await page.addInitScript(() => {
    sessionStorage.setItem("test-document-loads", String(Number(sessionStorage.getItem("test-document-loads")) + 1));
  });
  await page.route(/\/MediaRoutes(?:\.tsx|-[^/]+\.js)(?:\?|$)/, (route) =>
    route.fulfill({ status: 404, headers: { "cache-control": "no-store" }, body: "Build asset missing" }));
  await page.goto("/");
  await Promise.all([
    page.waitForEvent("load"),
    page.getByRole("link", { name: "Медиа", exact: true }).click(),
  ]);
  await expect(page.getByRole("alert").getByRole("button", { name: "Обновить страницу" })).toBeVisible();
  expect(await page.evaluate(() => sessionStorage.getItem("test-document-loads"))).toBe("2");
  await page.getByRole("link", { name: "Обзор", exact: true }).click();
  await expect(page).toHaveURL(/\/$/);
  await expect(page.getByRole("alert")).toHaveCount(0);
});

test("refreshes continue watching after returning from a series", async ({ page }) => {
  await mockAuthenticatedMedia(page, true);
  await page.goto("/media");

  await expect(page.getByText("ПРОДОЛЖИТЬ ПРОСМОТР")).toHaveCount(0);
  await page.getByRole("button", { name: "Подробнее", exact: true }).click();
  await expect(page).toHaveURL(/\/media\/series\/101$/);
  await page.goBack();

  await expect(page.getByText("Тестовый сериал — Первая серия")).toBeVisible();
  await expect(page.getByText("37% просмотрено")).toBeVisible();
});

test("a catalog movie found in search opens its linked series and keeps search in history", async ({ page }) => {
  await mockAuthenticatedMedia(page, false);
  await page.route("**/api/media", (route) => route.fulfill({
    json: { configured: true, tmdb: true, nowPlaying: [], downloads: [] },
  }));
  await page.route("**/api/media/tmdb/search?*", (route) => route.fulfill({
    json: [{ kind: "movie", tmdbId: 700, title: "Карточка каталога", year: 2026 }],
  }));
  await page.route("**/api/media/title/movie/700", (route) => route.fulfill({
    json: { ...seriesDetail, jellyfinId: "", hasFile: false, seriesTarget: { jellyfinId: "series-1" } },
  }));
  await page.goto("/media/discover");
  await page.getByPlaceholder("Поиск фильмов и сериалов…").fill("Карточка");
  await page.getByRole("button", { name: /Карточка каталога/ }).click();
  await expect(page).toHaveURL(/\/media\/jellyfin\/series\/series-1$/);
  await expect(page.getByText("Вторая серия", { exact: true }).first()).toBeVisible();
  await page.goBack();
  await expect(page).toHaveURL(/\/media\/discover$/);
});

test("a retired Jellyfin movie autoplay link plays the corresponding episode", async ({ page }) => {
  await mockAuthenticatedMedia(page, false);
  await page.route("**/api/media/detail/movie/retired", (route) => route.fulfill({
    json: { ...seriesDetail, hasFile: false, seriesTarget: { jellyfinId: "series-1", episodeId: "episode-2" } },
  }));
  const playback: string[] = [];
  await page.route("**/api/media/play/*", (route) => {
    playback.push(new URL(route.request().url()).pathname);
    return route.fulfill({ json: { url: null } });
  });
  await page.goto("/media/jellyfin/movie/retired?autoplay=1&play=retired&title=Wrong");
  await expect(page).toHaveURL(/\/media\/jellyfin\/series\/series-1\?autoplay=1&play=episode-2$/);
  await expect.poll(() => playback).toContain("/api/media/play/episode-2");
  expect(playback).not.toContain("/api/media/play/retired");
});

test("marks watched episodes in the season rail", async ({ page }) => {
  const watchedDetail = {
    ...seriesDetail,
    seasons: seriesDetail.seasons.map((season) => ({
      ...season,
      episodes: season.episodes.map((episode, index) => ({
        ...episode,
        played: index === 0,
      })),
    })),
  };
  await mockAuthenticatedMedia(page, false, watchedDetail);
  await page.goto("/media/series/101");

  const watchedEpisode = page.getByRole("article", { name: /S01E01.*Первая серия/ });
  await expect(watchedEpisode.getByText("Просмотрено")).toBeVisible();
  await expect(page.getByRole("article", { name: /S01E02.*Вторая серия/ }).getByText("Просмотрено")).toHaveCount(0);
});

test("shows buffered video separately from playback progress", async ({ page }) => {
  await mockAuthenticatedMedia(page, false);
  await page.goto("/media/series/101");
  await page.getByTitle("Воспроизвести").first().click();

  const video = page.locator("video");
  await expect(video).toBeVisible();
  await video.evaluate((element) => {
    Object.defineProperties(element, {
      duration: { configurable: true, value: 100 },
      currentTime: { configurable: true, value: 20, writable: true },
      buffered: {
        configurable: true,
        value: {
          length: 1,
          start: () => 0,
          end: () => 65,
        },
      },
    });
    element.dispatchEvent(new Event("durationchange"));
    element.dispatchEvent(new Event("timeupdate"));
    element.dispatchEvent(new Event("progress"));
  });

  await expect(page.getByTestId("player-buffered")).toHaveAttribute("style", /width: 65%/);
  await expect(page.getByTestId("player-progress")).toHaveAttribute("style", /width: 20%/);
});

test("shows a loading indicator until video starts playing", async ({ page }) => {
  await mockAuthenticatedMedia(page, false);
  await page.goto("/media/series/101");
  await page.getByTitle("Воспроизвести").first().click();

  const loading = page.getByRole("status", { name: "Видео загружается" });
  await expect(loading).toBeVisible();

  await page.locator("video").evaluate((element) => {
    element.dispatchEvent(new Event("loadedmetadata"));
    element.dispatchEvent(new Event("playing"));
  });
  await expect(loading).toHaveCount(0);
});

async function mockNativeHls(page: Page) {
  await page.addInitScript(() => {
    HTMLMediaElement.prototype.canPlayType = (type) => type.includes("mpegurl") ? "probably" : "";
    HTMLMediaElement.prototype.play = async function () {
      this.dataset.playAttempts = String(Number(this.dataset.playAttempts ?? 0) + 1);
    };
    HTMLMediaElement.prototype.load = function () {
      this.dataset.loadAttempts = String(Number(this.dataset.loadAttempts ?? 0) + 1);
    };
    const sourceUrls = new WeakMap<HTMLMediaElement, string>();
    Object.defineProperty(HTMLMediaElement.prototype, "src", {
      get() { return sourceUrls.get(this) ?? ""; },
      set(url: string) { sourceUrls.set(this, url); },
    });
  });
  await page.route(/\/api\/media\/play\/episode-1(?:\?|$)/, (route) => route.fulfill({
    json: {
      url: "/api/media/jellyfin/test-stream.m3u8",
      nativeUrl: "/api/media/hls/test-ticket/master.m3u8",
      playSessionId: "play-session-1",
      mediaSourceId: "episode-1",
      linked: true,
    },
  }));
}

async function openVideoFitPlayer(page: Page) {
  await page.goto("/media/jellyfin/series/series-1?autoplay=1&play=episode-1");
  await page.locator("video[data-play-attempts]").waitFor();
}

test("switches video fit and restores it after a reload", async ({ page }) => {
  await mockAuthenticatedMedia(page, false);
  await mockNativeHls(page);
  await openVideoFitPlayer(page);

  const video = page.locator("video");
  const fit = page.getByRole("button", { name: "Оригинальные пропорции", exact: true });
  await expect(video).toHaveCSS("object-fit", "cover");
  await expect(fit).toHaveAttribute("aria-pressed", "false");
  await expect(fit).toHaveAttribute("title", "Оригинальные пропорции");
  await fit.click();
  await expect(video).toHaveCSS("object-fit", "contain");
  await expect(fit).toHaveAttribute("aria-pressed", "true");
  await expect(fit).toHaveAttribute("title", "Заполнить экран");
  expect(await page.evaluate(() => localStorage.getItem("pultra-video-fit"))).toBe("contain");

  await page.reload();
  await page.locator("video[data-play-attempts]").waitFor();
  await expect(fit).toHaveAttribute("aria-pressed", "true");
  await expect(video).toHaveCSS("object-fit", "contain");
  await fit.press("Space");
  await expect(video).toHaveCSS("object-fit", "cover");
  expect(await page.evaluate(() => localStorage.getItem("pultra-video-fit"))).toBe("cover");
});

test("keeps the video fit control and seek bar usable at phone width", async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 640 });
  await mockAuthenticatedMedia(page, false);
  await mockNativeHls(page);
  await page.addInitScript(() => {
    Object.defineProperty(document, "pictureInPictureEnabled", { value: true });
    HTMLVideoElement.prototype.requestPictureInPicture = async () => {
      throw new DOMException("Picture-in-picture unavailable in test");
    };
  });
  await openVideoFitPlayer(page);

  const controls = page.locator(".media-player-controls");
  const fit = controls.getByRole("button", { name: "Оригинальные пропорции" });
  const mute = controls.getByRole("button", { name: /ключить звук/ });
  const fullscreen = controls.getByRole("button", { name: "Во весь экран" });
  await expect(mute).toBeInViewport({ ratio: 1 });
  await expect(fit).toBeInViewport({ ratio: 1 });
  await expect(fullscreen).toBeInViewport({ ratio: 1 });
  await expect(controls.getByRole("button", { name: "Картинка в картинке" })).toBeInViewport({ ratio: 1 });
  await expect(controls.getByRole("button", { name: /Следующая серия/ })).toBeInViewport({ ratio: 1 });
  await expect(controls.getByRole("button", { name: /Остановить/ })).toBeInViewport({ ratio: 1 });
  await expect(fit.locator("xpath=preceding-sibling::*[1]")).toHaveAccessibleName(/ключить звук/);
  await expect(fit.locator("xpath=following-sibling::*[1]")).toHaveAccessibleName("Во весь экран");
  expect((await page.getByTestId("player-progress").locator("..").boundingBox())!.width).toBeGreaterThan(100);
  await fit.click();
  await expect(page.locator("video")).toHaveCSS("object-fit", "contain");
});

test.describe("desktop element fullscreen", () => {
  // Playwright's mobile WebKit context does not expose the element Fullscreen API.
  test.use({ isMobile: false, hasTouch: false });

  test("preserves video fit and allows toggling it in element fullscreen", async ({ page }) => {
    await mockAuthenticatedMedia(page, false);
    await mockNativeHls(page);
    await openVideoFitPlayer(page);

    const video = page.locator("video");
    const fit = page.getByRole("button", { name: "Оригинальные пропорции" });
    const fullscreen = page.getByRole("button", { name: "Во весь экран" });
    await fit.click();
    await fullscreen.click();
    await expect.poll(() => video.evaluate((element) => Boolean(element.closest(":fullscreen")))).toBe(true);
    await expect(video).toHaveCSS("object-fit", "contain");
    await fit.click();
    await expect(video).toHaveCSS("object-fit", "cover");
    await page.getByRole("button", { name: "Выйти из полноэкранного режима" }).click();
    await expect.poll(() => page.evaluate(() => document.fullscreenElement === null)).toBe(true);
    await expect(video).toHaveCSS("object-fit", "cover");
  });
});

test("keeps video fit usable when fullscreen and preference storage are unavailable", async ({ page }) => {
  await mockAuthenticatedMedia(page, false);
  await mockNativeHls(page);
  await page.addInitScript(() => {
    Object.defineProperty(document, "fullscreenEnabled", { value: false });
    const { getItem, setItem } = Storage.prototype;
    Storage.prototype.getItem = function (key) {
      if (key === "pultra-video-fit") throw new DOMException("Storage unavailable", "SecurityError");
      return getItem.call(this, key);
    };
    Storage.prototype.setItem = function (key, value) {
      if (key === "pultra-video-fit") throw new DOMException("Storage unavailable", "QuotaExceededError");
      setItem.call(this, key, value);
    };
  });
  await openVideoFitPlayer(page);

  const video = page.locator("video");
  const fit = page.getByRole("button", { name: "Оригинальные пропорции" });
  await expect(video).toHaveCSS("object-fit", "cover");
  await page.getByRole("button", { name: "Во весь экран" }).click();
  const exit = page.getByRole("button", { name: "Выйти из полноэкранного режима" });
  await expect(exit).toBeVisible();
  await expect.poll(() => video.evaluate((element) => element.clientHeight)).toBe(
    await page.evaluate(() => window.innerHeight),
  );
  await fit.click();
  await expect(video).toHaveCSS("object-fit", "contain");
  await exit.click();
  await expect(page.getByRole("button", { name: "Во весь экран" })).toBeVisible();
  await expect(video).toHaveCSS("object-fit", "contain");
});

test("clears loading when native HLS resumes after a seek without another playing event", async ({ page }) => {
  await mockAuthenticatedMedia(page, false);
  await mockNativeHls(page);
  await page.goto("/media/jellyfin/series/series-1?autoplay=1&play=episode-1&resume=32");

  const video = page.locator("video");
  const loading = page.getByRole("status", { name: "Видео загружается" });
  await expect(video).toHaveJSProperty("src", "/api/media/hls/test-ticket/master.m3u8");
  await video.evaluate((element) => {
    Object.defineProperties(element, {
      duration: { value: 100 },
      paused: { value: false },
      currentTime: { value: 0, writable: true },
      readyState: { value: HTMLMediaElement.HAVE_CURRENT_DATA },
      seeking: { value: false, writable: true },
    });
    element.dispatchEvent(new Event("loadedmetadata"));
  });
  await expect(video).toHaveJSProperty("currentTime", 32);
  await video.evaluate((element) => {
    element.dispatchEvent(new Event("playing"));
    Object.defineProperty(element, "seeking", { value: true });
    element.dispatchEvent(new Event("seeking"));
    element.dispatchEvent(new Event("waiting"));
    // A timeupdate caused by the actual jump should not hide the spinner.
    element.currentTime = 90;
    element.dispatchEvent(new Event("timeupdate"));
  });
  await expect(loading).toBeVisible();
  await video.evaluate((element) => {
    Object.defineProperty(element, "seeking", { value: false });
    element.currentTime = 90.3;
    element.dispatchEvent(new Event("timeupdate"));
  });
  await expect(loading).toHaveCount(0);
});

test("replaces a silent startup stall with a retry action", async ({ page }) => {
  await page.clock.install();
  await mockAuthenticatedMedia(page, false);
  await page.route("**/api/media/jellyfin/test-stream.m3u8", () => new Promise(() => {}));
  await page.goto("/media/series/101");
  await page.getByTitle("Воспроизвести").first().click();
  const loading = page.getByRole("status", { name: "Видео загружается" });
  await expect(loading).toBeVisible();

  await page.clock.fastForward(40_000);
  await expect(page.getByRole("alert").getByRole("button", { name: "Повторить" })).toBeVisible();
  await expect(loading).toHaveCount(0);
  await page.getByRole("button", { name: "Повторить" }).click();
  await expect(loading).toBeVisible();
});

test("restarts stalled native playback and restores the position on metadata", async ({ page }) => {
  await page.clock.install();
  await mockAuthenticatedMedia(page, false);
  await mockNativeHls(page);
  await page.goto("/media/series/101");
  await page.getByTitle("Воспроизвести").first().click();

  const video = page.locator("video");
  await expect(video).toHaveAttribute("data-play-attempts", "1");
  await video.evaluate((element) => {
    Object.defineProperties(element, {
      paused: { configurable: true, value: false },
      ended: { configurable: true, value: false },
      duration: { configurable: true, value: 100 },
      currentTime: { configurable: true, value: 12, writable: true },
    });
    element.dispatchEvent(new Event("playing"));
    element.dispatchEvent(new Event("waiting"));
  });
  await page.clock.fastForward(7_000);
  await expect(video).toHaveAttribute("data-load-attempts", "1");
  await video.evaluate((element) => {
    element.currentTime = 0;
    element.dispatchEvent(new Event("loadedmetadata"));
  });
  await expect(video).toHaveAttribute("data-play-attempts", "2");
  await expect(video).toHaveJSProperty("currentTime", 12);
});

test("removes the cinematic vignette while video is playing", async ({ page }) => {
  await mockAuthenticatedMedia(page, false);
  await page.goto("/media/series/101");
  await page.getByTitle("Воспроизвести").first().click();

  const video = page.locator("video");
  const vignette = page.getByTestId("player-vignette");
  await expect(vignette).toHaveAttribute("style", /opacity: 1/);

  await video.evaluate((element) => element.dispatchEvent(new Event("play")));
  await expect(vignette).toHaveAttribute("style", /opacity: 0/);

  await video.evaluate((element) => element.dispatchEvent(new Event("pause")));
  await expect(vignette).toHaveAttribute("style", /opacity: 1/);
});


test("cast opens the actor and links back into the media catalog", async ({ page }) => {
  await mockAuthenticatedMedia(page, false);
  await page.route("**/api/media/cast/series/101?*", route => route.fulfill({ json: {
    configured: true, cast: [{ id: 81, name: "Вера Орлова", character: "Капитан", profile: null }],
  } }));
  await page.route("**/api/media/person/81", route => route.fulfill({ json: {
    id: 81, name: "Вера Орлова", profile: null, biography: "Биография актрисы.",
    birthday: "1975-12-20", deathday: null, placeOfBirth: "Москва",
    filmography: [{ kind: "series", tmdbId: 101, title: "Тестовый сериал", year: 2026, character: "Капитан", poster: null }],
  } }));
  await page.goto("/media/series/101");
  await page.getByRole("link", { name: "Вера Орлова Капитан" }).click();
  await expect(page).toHaveURL(/\/media\/person\/81$/);
  await expect(page.getByRole("heading", { name: "Вера Орлова" })).toBeVisible();
  await expect(page.getByText("Биография актрисы.")).toBeVisible();
  await page.getByRole("link", { name: /Тестовый сериал.*Капитан/ }).click();
  await expect(page).toHaveURL(/\/media\/series\/101$/);
  await page.goBack();
  await expect(page.getByRole("heading", { name: "Вера Орлова" })).toBeVisible();
  await page.getByRole("button", { name: "Назад", exact: true }).click();
  await expect(page).toHaveURL(/\/media\/series\/101$/);
});
