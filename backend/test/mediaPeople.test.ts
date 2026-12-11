import assert from "node:assert/strict";
import { type AddressInfo } from "node:net";
import { type Server } from "node:http";
import { after, before, test } from "node:test";
import express from "express";

let server: Server;
let base: string;
let reloadConfig: () => unknown;
const nativeFetch = globalThis.fetch;
const calls: string[] = [];
const img = "https://image.tmdb.org/t/p/original";

before(async () => {
  process.env.ENV_FILE_PATH = "/nonexistent/pultra-test-media-people";
  process.env.APP_TOKEN = "people-fixture";
  process.env.TMDB_API_KEY = "provider-fixture";
  const { apiRouter } = await import("../src/api/index.js");
  const { jwtAuth } = await import("../src/middleware/jwtAuth.js");
  ({ reloadConfig } = await import("../src/config.js"));
  const app = express().use("/api", jwtAuth, apiRouter);
  server = await new Promise<Server>(resolve => {
    const listener = app.listen(0, "127.0.0.1", () => resolve(listener));
  });
  base = "http://127.0.0.1:" + (server.address() as AddressInfo).port + "/api/media/";
  globalThis.fetch = async input => {
    const u = new URL(String(input));
    assert.equal(u.origin, "https://api.themoviedb.org");
    assert.equal(u.searchParams.get("language"), "ru-RU");
    calls.push(u.pathname);
    switch (u.pathname) {
      case "/3/movie/14/credits":
        return Response.json({ cast: [
          { id: 4, original_name: "Second", order: 7 },
          { id: 2, name: " Первая ", order: 0, character: "Лара", profile_path: "/actor.jpg" },
          { id: 2, name: "Первая", order: 1, character: "Лара" },
          { id: 0, name: "Без ID" }, { id: 5, name: " " }, null,
        ] });
      case "/3/find/38":
        assert.equal(u.searchParams.get("external_source"), "tvdb_id");
        return Response.json({ tv_results: [{ id: 92 }] });
      case "/3/find/39": return Response.json({ tv_results: [] });
      case "/3/tv/92/aggregate_credits":
        return Response.json({ cast: [{ id: 2, name: "Первая", roles: [
          { character: "Лара" }, { character: "Сестра" }, { character: "Лара" },
        ] }] });
      case "/3/person/2":
        assert.equal(u.searchParams.get("append_to_response"), "combined_credits,translations");
        return Response.json({ id: 2, name: "Первая", profile_path: "/actor.jpg", biography: " ", birthday: "1982-10-03",
          place_of_birth: "Москва", translations: { translations: [
            { iso_639_1: "en", data: { biography: "Actor and producer." } },
          ] }, combined_credits: { cast: [
            { id: 14, media_type: "movie", title: "Фильм", release_date: "2015-04-19", character: "Лара", poster_path: "/film.jpg" },
            { id: 14, media_type: "tv", original_name: "Series", first_air_date: "2022-01-01", character: "Сестра" },
            { id: 14, media_type: "movie", title: "Фильм", character: "Двойник" },
            { id: 18, media_type: "person", name: "Не тайтл" }, { id: 0, media_type: "movie", title: "Без ID" },
          ], crew: [{ id: 40, media_type: "movie", title: "Не актёрская роль" }] } });
      case "/3/person/3": return new Response("sensitive-provider-diagnostic", { status: 429 });
      case "/3/movie/15/credits": return Response.json({ cast: [] });
      default: return new Response(null, { status: 404 });
    }
  };
});

after(async () => {
  globalThis.fetch = nativeFetch;
  if (server) await new Promise<void>(resolve => server.close(() => resolve()));
});

function get(path: string, authenticated = true) {
  return nativeFetch(base + path, { headers: authenticated ? { Authorization: "Bearer people-fixture" } : {} });
}

test("title cast uses movie billing and TV-wide roles, resolving external TVDB IDs", async () => {
  const movie = await get("cast/movie/14");
  assert.equal(movie.status, 200);
  assert.deepEqual(await movie.json(), { configured: true, cast: [
    { id: 2, name: "Первая", profile: img + "/actor.jpg", character: "Лара" },
    { id: 4, name: "Second", profile: null, character: null },
  ] });
  const tv = await get("cast/series/38?idType=tvdb");
  assert.equal(tv.status, 200);
  assert.deepEqual((await tv.json()).cast, [{ id: 2, name: "Первая", profile: null, character: "Лара / Сестра" }]);
  assert.deepEqual(await (await get("cast/movie/15")).json(), { configured: true, cast: [] });
});

test("person detail normalizes acting credits, dates, portrait and alternate biography", async () => {
  const response = await get("person/2");
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), {
    id: 2, name: "Первая", profile: img + "/actor.jpg", birthday: "1982-10-03", deathday: null,
    placeOfBirth: "Москва", biography: "Actor and producer.", filmography: [
      { kind: "series", tmdbId: 14, title: "Series", year: 2022, overview: "", poster: null, backdrop: null, rating: null, character: "Сестра" },
      { kind: "movie", tmdbId: 14, title: "Фильм", year: 2015, overview: "", poster: img + "/film.jpg", backdrop: null,
        rating: null, character: "Лара / Двойник" },
    ],
  });
});

test("routes enforce auth and valid IDs and distinguish missing data from provider failures", async () => {
  const before = calls.length;
  assert.equal((await get("person/2", false)).status, 401);
  for (const path of ["cast/people/2", "cast/movie/14?idType=tvdb", "cast/series/1?idType=jf", "person/1.5", "person/0"]) {
    assert.equal((await get(path)).status, 400, path);
  }
  assert.equal(calls.length, before);
  for (const path of ["cast/series/39?idType=tvdb", "cast/movie/404", "person/404"]) {
    assert.equal((await get(path)).status, 404, path);
  }
  const failed = await get("person/3");
  assert.equal(failed.status, 502);
  assert.doesNotMatch(await failed.text(), /sensitive-provider-diagnostic/);
});

test("missing optional provider leaves cast empty and direct person unavailable", async () => {
  const before = calls.length;
  delete process.env.TMDB_API_KEY;
  reloadConfig();
  try {
    const cast = await get("cast/movie/14");
    assert.equal(cast.status, 200);
    assert.deepEqual(await cast.json(), { configured: false, cast: [] });
    assert.equal((await get("person/2")).status, 503);
    assert.equal(calls.length, before);
  } finally {
    process.env.TMDB_API_KEY = "provider-fixture";
    reloadConfig();
  }
});
