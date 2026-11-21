import assert from "node:assert/strict";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

test("old movie IDs resolve within the viewer's library and valid movies keep their identity", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "pultra-jellyfin-alias-"));
  process.env.DATABASE_URL = "file:" + join(dir, "library.db");
  process.env.JELLYFIN_URL = "http://jellyfin.test";
  process.env.JELLYFIN_API_KEY = "test";
  const { prisma } = await import("../src/db/client.js");
  const { getMoviePageDetail } = await import("../src/integrations/media.js");
  t.after(async () => {
    await prisma.$disconnect();
    await rm(dir, { recursive: true, force: true });
  });
  const migration = new URL("../prisma/migrations/20261121140000_jellyfin_item_alias/migration.sql", import.meta.url);
  await prisma.$executeRawUnsafe(await readFile(migration, "utf8"));
  await prisma.jellyfinItemAlias.createMany({ data: [
    { oldId: "retired", itemId: "episode" },
    { oldId: "private", itemId: "hidden" },
    { oldId: "movie", itemId: "episode" },
  ] });
  t.mock.method(globalThis, "fetch", async (url: URL | string) => {
    switch (new URL(url).pathname) {
      case "/Users": return Response.json([{ Id: "viewer" }]);
      case "/Users/viewer/Items/episode":
        return Response.json({ Type: "Episode", SeriesId: "series", ProviderIds: { Tmdb: "123" } });
      case "/Users/viewer/Items/movie": return Response.json({ Type: "Movie", Name: "Film" });
      default: return new Response(null, { status: 404 });
    }
  });
  const ctx = { appUserId: "app-token" };
  const episode = await getMoviePageDetail("retired", ctx);
  assert.deepEqual(episode.seriesTarget, { jellyfinId: "series", episodeId: "episode" });
  assert.equal(episode.tmdbId, null);
  const hidden = await getMoviePageDetail("private", ctx);
  assert.equal(hidden.seriesTarget, undefined);
  assert.equal(hidden.jellyfinId, "private");
  const movie = await getMoviePageDetail("movie", ctx);
  assert.equal(movie.seriesTarget, undefined);
  assert.equal(movie.jellyfinId, "movie");
  assert.equal(movie.hasFile, true);
});
