import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, test, type TestContext } from "node:test";
import { once } from "node:events";
import express from "express";
import jwt from "jsonwebtoken";
import { fetch as httpFetch } from "undici";

const temp = mkdtempSync(join(tmpdir(), "pultra-jellyfin-auth-"));
const database = join(temp, "test.db");
process.env.DATABASE_URL = `file:${database}`;
process.env.ENV_FILE_PATH = join(temp, "no-overrides");
process.env.JELLYFIN_URL = " https://jellyfin.test/base/// ";
process.env.JELLYFIN_API_KEY = "test-service-key";
const migrations = new URL("../prisma/migrations/", import.meta.url);
for (const entry of readdirSync(migrations, { withFileTypes: true }).filter((entry) => entry.isDirectory()).sort((a, b) => a.name.localeCompare(b.name))) {
  execFileSync("sqlite3", [database], { input: readFileSync(new URL(`${entry.name}/migration.sql`, migrations)) });
}
const { config } = await import("../src/config.js");
const { prisma } = await import("../src/db/client.js");
const {
  authenticateJellyfinUser, checkJellyfinUserResponse, ensureJellyfinUser,
  JellyfinAuthRequired, jellyfinUserHeaders, setJellyfinPassword,
} = await import("../src/integrations/jellyfinUsers.js");
const { approveUser, createPendingUser, createUser, refreshUserJellyfinTokenOnLogin, updateUser, verifyUserCredentials } =
  await import("../src/auth/users.js");
const { getPlaybackPath, canUseVideoTransport, jellyfinDownload, jellyfinProxy, reportPlaybackEvent } =
  await import("../src/integrations/media.js");

after(async () => {
  await prisma.$disconnect();
  rmSync(temp, { recursive: true, force: true });
});

type RequestDetails = {
  url: string; method?: string; headers: Headers; body?: Record<string, unknown>;
};

function mockJellyfin(t: TestContext, reply: (req: RequestDetails) => Response) {
  const requests: RequestDetails[] = [];
  t.mock.method(globalThis, "fetch", async (url: string | URL, init?: RequestInit) => {
    const request = {
      url: String(url), method: init?.method, headers: new Headers(init?.headers),
      body: init?.body ? JSON.parse(String(init.body)) : undefined,
    };
    requests.push(request);
    return reply(request);
  });
  return requests;
}

const jellyfinRoot = "https://jellyfin.test/base";
const serviceHeader = 'MediaBrowser Token="test-service-key"';
const noContent = () => new Response(null, { status: 204 });

test("login normalizes the configured base URL, uses per-user DeviceIds and omits an empty token", async (t) => {
  assert.equal(config.media.jellyfin.url, jellyfinRoot);
  const requests = mockJellyfin(t, () => Response.json({
    User: { Id: "jf-id", Name: "Media User" }, AccessToken: "new-session",
  }));
  for (const appUserId of ["first", "second"]) {
    const auth = await authenticateJellyfinUser({ appUserId, username: "Media User", password: "some password" });
    assert.deepEqual(auth, { userId: "jf-id", username: "Media User", accessToken: "new-session" });
    const req = requests.at(-1)!;
    assert.equal(req.url, jellyfinRoot + "/Users/AuthenticateByName");
    assert.equal(req.method, "POST");
    assert.deepEqual(req.body, { Username: "Media User", Pw: "some password" });
    const header = req.headers.get("authorization")!;
    assert.match(header, new RegExp(`DeviceId="pultra-${appUserId}"`));
    assert.doesNotMatch(header, /Token=/i);
    assert.equal(req.headers.has("x-emby-authorization"), false);
    assert.equal(req.headers.has("x-emby-token"), false);
    assert.equal(jellyfinUserHeaders("new-session", appUserId).Authorization, header + ', Token="new-session"');
  }
});

test("login distinguishes denied credentials from an upstream failure", async (t) => {
  let status = 401;
  mockJellyfin(t, () => new Response("upstream credentials must never leak", { status }));
  const input = { appUserId: "first", username: "name", password: "secret" };
  assert.equal(await authenticateJellyfinUser(input), null);
  status = 403;
  assert.equal(await authenticateJellyfinUser(input), null);
  status = 500;
  await assert.rejects(authenticateJellyfinUser(input), { message: "Jellyfin AuthenticateByName responded 500" });
});

test("ensure reuses an existing profile without replacing its password", async (t) => {
  const requests = mockJellyfin(t, () => Response.json([{ Id: "existing", Name: "Main User" }]));
  assert.deepEqual(await ensureJellyfinUser({ username: "main USER", password: "local password" }), { id: "existing", name: "Main User" });
  assert.deepEqual(requests.map((r) => r.url), [jellyfinRoot + "/Users"]);
  assert.equal(requests[0].headers.get("authorization"), serviceHeader);
});

test("ensure creates a Jellyfin profile with its password and configures the default policy", async (t) => {
  const requests = mockJellyfin(t, ({ url }) => {
    if (url.endsWith("/Users")) return Response.json([]);
    if (url.endsWith("/New")) return Response.json({ Id: "created", Name: "viewer" });
    if (url.endsWith("/created")) return Response.json({ Policy: { EnableRemoteAccess: true } });
    return noContent();
  });
  assert.deepEqual(await ensureJellyfinUser({ username: "viewer", password: "secret" }), { id: "created", name: "viewer" });
  assert.deepEqual(requests.map((r) => r.url.slice(jellyfinRoot.length)), ["/Users", "/Users/New", "/Users/created", "/Users/created/Policy"]);
  assert.deepEqual(requests[1].body, { Name: "viewer", Password: "secret" });
  assert.deepEqual(requests[3].body, {
    EnableRemoteAccess: true, IsAdministrator: false, IsDisabled: false,
    EnableAllFolders: true, EnableMediaPlayback: true, EnableLiveTvAccess: false,
  });
  for (const req of requests) assert.equal(req.headers.get("authorization"), serviceHeader);
});

test("a verified admin sets the new password in one request", async (t) => {
  await prisma.appUser.create({ data: {
    id: "administrator", username: "admin", role: "admin", passwordHash: "unused",
    jellyfinUserId: "jf-admin", jellyfinAccessToken: "admin-session",
  } });
  t.after(() => prisma.appUser.delete({ where: { id: "administrator" } }));
  const requests = mockJellyfin(t, ({ url }) => url.endsWith("/Users/Me")
    ? Response.json({ Id: "jf-admin", Policy: { IsAdministrator: true } }) : noContent());
  await setJellyfinPassword("target", "new password");
  assert.deepEqual(requests.map((r) => r.url.slice(jellyfinRoot.length)), ["/Users/Me", "/Users/target/Password"]);
  assert.deepEqual(requests[1].body, { NewPw: "new password" });
  for (const req of requests) assert.equal(req.headers.get("authorization"), jellyfinUserHeaders("admin-session", "administrator").Authorization);
  await setJellyfinPassword("jf-admin", "new admin password");
  assert.equal(requests.at(-1)?.url, jellyfinRoot + "/Users/Password");
  assert.deepEqual(requests.at(-1)?.body, { NewPw: "new admin password" });
});

test("an expired admin session is invalidated and falls back to the API key", async (t) => {
  await prisma.appUser.create({ data: {
    id: "expired", username: "expired", role: "admin", passwordHash: "unused",
    jellyfinUserId: "jf-admin", jellyfinAccessToken: "old-session",
  } });
  t.after(() => prisma.appUser.delete({ where: { id: "expired" } }));
  const requests = mockJellyfin(t, ({ url }) => url.endsWith("/Users/Me") ? new Response(null, { status: 401 }) : noContent());
  await setJellyfinPassword("target", "new password");
  assert.equal((await prisma.appUser.findUniqueOrThrow({ where: { id: "expired" } })).jellyfinAccessToken, null);
  assert.deepEqual(requests.slice(1).map((r) => r.headers.get("authorization")), [serviceHeader]);
});

test("a rejected password change does not reset the existing password", async (t) => {
  const requests = mockJellyfin(t, () => new Response("private", { status: 400 }));
  await assert.rejects(setJellyfinPassword("target", "new password"), /смену пароля \(HTTP 400\)/);
  assert.equal(requests.length, 1);
  assert.deepEqual(requests[0].body, { NewPw: "new password" });
});

test("a stale 401 leaves a newer token intact and the current 401 clears it", async (t) => {
  await prisma.appUser.create({ data: { id: "viewer", username: "viewer", passwordHash: "unused",
    jellyfinUserId: "jf-viewer", jellyfinAccessToken: "newer" } });
  t.after(() => prisma.appUser.delete({ where: { id: "viewer" } }));
  for (const [rejected, remaining] of [["older", "newer"], ["newer", null]] as const) {
    const res = new Response("private", { status: 401 });
    await assert.rejects(checkJellyfinUserResponse(res, "viewer", rejected), JellyfinAuthRequired);
    assert.equal(res.bodyUsed, true);
    assert.equal((await prisma.appUser.findUniqueOrThrow({ where: { id: "viewer" } })).jellyfinAccessToken, remaining);
  }
});

test("video playback, permissions, HLS and progress detect a revoked Jellyfin session", async (t) => {
  const id = "video-viewer";
  const itemId = "a".repeat(32);
  await prisma.appUser.create({ data: { id, username: id, passwordHash: "unused", jellyfinUserId: "jf-viewer" } });
  t.after(() => prisma.appUser.delete({ where: { id } }));
  let allowVisibility = false;
  const requests = mockJellyfin(t, ({ url }) => {
    if (allowVisibility && new URL(url).pathname.endsWith(`/Items/${itemId}`)) return Response.json({ MediaType: "Video" });
    return new Response("private", { status: 401 });
  });
  for (const operation of [
    () => getPlaybackPath(itemId, { appUserId: id }),
    () => canUseVideoTransport(itemId, { appUserId: id }),
    () => reportPlaybackEvent("progress", { itemId }, { appUserId: id }),
    () => {
      allowVisibility = true;
      return jellyfinProxy(`videos/${itemId}/master.m3u8`, new URLSearchParams(), { appUserId: id });
    },
  ]) {
    await prisma.appUser.update({ where: { id }, data: { jellyfinAccessToken: "video-session" } });
    await assert.rejects(operation, JellyfinAuthRequired);
    assert.equal((await prisma.appUser.findUniqueOrThrow({ where: { id } })).jellyfinAccessToken, null);
    assert.equal(requests.at(-1)?.headers.get("authorization"), jellyfinUserHeaders("video-session", id).Authorization);
  }

  const ctx = { appUserId: id };
  const requestCount = requests.length;
  await assert.rejects(getPlaybackPath(itemId, ctx), JellyfinAuthRequired);
  await assert.rejects(canUseVideoTransport(itemId, ctx), JellyfinAuthRequired);
  await assert.rejects(jellyfinProxy(`videos/${itemId}/master.m3u8`, new URLSearchParams(), ctx), JellyfinAuthRequired);
  await assert.rejects(jellyfinDownload(itemId, undefined, ctx), JellyfinAuthRequired);
  assert.equal(requests.length, requestCount);
});

test("TV direct playback requires a Pultra JWT and proxies Jellyfin ranges for the linked user", async (t) => {
  const id = "tv-viewer";
  const itemId = "b".repeat(32);
  const inaccessibleId = "c".repeat(32);
  await prisma.appUser.create({ data: {
    id, username: id, passwordHash: "unused", jellyfinUserId: "jf-tv", jellyfinAccessToken: "tv-session",
  } });
  t.after(() => prisma.appUser.delete({ where: { id } }));
  const requests = mockJellyfin(t, ({ url }) => {
    if (url.includes(inaccessibleId)) return Response.json({ MediaType: "Video", PlayAccess: "None" });
    if (url.includes(`/Items/${itemId}`)) return Response.json({ MediaType: "Video" });
    if (url.endsWith(`/Videos/${itemId}/stream?Static=true`)) return new Response("0123", {
      status: 206,
      headers: { "Content-Range": "bytes 20-23/24", "Accept-Ranges": "bytes", "Content-Type": "video/x-matroska" },
    });
    return new Response(null, { status: 404 });
  });
  const { apiRouter } = await import("../src/api/index.js");
  const { jwtAuth } = await import("../src/middleware/jwtAuth.js");
  const app = express();
  app.use("/api", jwtAuth, apiRouter);
  const server = app.listen(0, "127.0.0.1");
  await once(server, "listening");
  t.after(() => new Promise<void>((resolve, reject) => server.close(error => error ? reject(error) : resolve())));
  const address = server.address();
  assert.ok(address && typeof address !== "string");
  const base = `http://127.0.0.1:${address.port}/api/media/direct/`;
  const token = jwt.sign({ uid: id, sub: id }, config.auth.jwtSecret);
  const headers = { Authorization: `Bearer ${token}`, Range: "bytes=20-23" };

  assert.equal((await httpFetch(base + itemId)).status, 401);
  assert.equal(requests.length, 0);
  assert.equal((await httpFetch(base + inaccessibleId, { headers })).status, 404);
  assert.equal(requests.length, 1);
  const playable = await httpFetch(base + itemId, { headers });
  assert.equal(playable.status, 206);
  assert.equal(playable.headers.get("content-range"), "bytes 20-23/24");
  assert.equal(playable.headers.get("cache-control"), "private, no-store");
  assert.equal(await playable.text(), "0123");
  assert.equal(requests.at(-1)?.headers.get("range"), "bytes=20-23");
  assert.equal(requests.at(-1)?.headers.get("authorization"), jellyfinUserHeaders("tv-session", id).Authorization);
});

test("native HLS authenticates playlists and byte ranges for one Jellyfin title", async (t) => {
  const id = "safari-viewer";
  const itemId = "1".repeat(32);
  const otherId = "2".repeat(32);
  await prisma.appUser.create({ data: {
    id, username: id, passwordHash: "unused", jellyfinUserId: "jf-safari", jellyfinAccessToken: "safari-session",
  } });
  t.after(() => prisma.appUser.delete({ where: { id } }));
  const requests = mockJellyfin(t, ({ url }) => {
    if (url.includes("/PlaybackInfo")) return Response.json({
      MediaSources: [{ Id: itemId, TranscodingUrl: `/videos/${itemId}/master.m3u8?ApiKey=upstream-secret` }],
    });
    if (url.includes(`/Items/${itemId}`)) return Response.json({ MediaType: "Video" });
    if (url.includes("master.m3u8")) return new Response(
      `#EXTM3U\n#EXT-X-MEDIA:TYPE=SUBTITLES,URI="Subtitles/0/subtitles.vtt?api_key=upstream-secret"\n/Videos/${itemId}/main.m3u8?MediaSourceId=${itemId}&api_key=upstream-secret\n`,
      { headers: { "Content-Type": "application/vnd.apple.mpegurl" } },
    );
    if (url.includes("main.m3u8")) return new Response(
      "#EXTM3U\n#EXTINF:4,\nhls1/main/0.ts?api_key=upstream-secret\n",
      { headers: { "Content-Type": "application/vnd.apple.mpegurl" } },
    );
    return new Response("0123", { status: 206, headers: {
      "Content-Range": "bytes 20-23/24", "Accept-Ranges": "bytes", "Content-Type": "video/mp2t",
    } });
  });
  const { apiRouter } = await import("../src/api/index.js");
  const { nativeHlsRouter } = await import("../src/api/nativeHls.js");
  const { jwtAuth } = await import("../src/middleware/jwtAuth.js");
  const app = express();
  app.use("/api/media/hls", nativeHlsRouter);
  app.use("/api", jwtAuth, apiRouter);
  const server = app.listen(0, "127.0.0.1");
  await once(server, "listening");
  t.after(() => new Promise<void>((resolve, reject) => server.close(error => error ? reject(error) : resolve())));
  const address = server.address();
  assert.ok(address && typeof address !== "string");
  const base = `http://127.0.0.1:${address.port}`;
  const token = jwt.sign({ uid: id, sub: id }, config.auth.jwtSecret);

  const playback = await httpFetch(`${base}/api/media/play/${itemId}?native=1`, {
    headers: { Authorization: `Bearer ${token}` },
  });
  assert.equal(playback.status, 200);
  const { nativeUrl } = await playback.json() as { nativeUrl: string };
  assert.match(nativeUrl, /^\/api\/media\/hls\//);
  assert.doesNotMatch(nativeUrl, /upstream-secret|safari-session/);
  assert.equal((await httpFetch(base + nativeUrl.replace(itemId, otherId))).status, 401);
  assert.equal((await httpFetch(base + nativeUrl.replace(/\/hls\/[^/]+/, "/hls/invalid"))).status, 401);
  const ticket = nativeUrl.split("/")[4];
  assert.equal((await httpFetch(base + "/api/media", { headers: { Authorization: `Bearer ${ticket}` } })).status, 401);

  const manifest = await httpFetch(base + nativeUrl);
  assert.equal(manifest.status, 200);
  assert.equal(manifest.headers.get("cache-control"), "private, no-store");
  const master = await manifest.text();
  assert.doesNotMatch(master, /upstream-secret/);
  const variantPath = master.split("\n").find(line => line.includes("main.m3u8"));
  assert.ok(variantPath?.startsWith("/api/media/hls/"));
  const variant = await httpFetch(base + variantPath);
  const segmentPath = (await variant.text()).split("\n").find(line => line.includes("0.ts"));
  assert.ok(segmentPath?.startsWith("/api/media/hls/"));
  const segment = await httpFetch(base + segmentPath, { headers: { Range: "bytes=20-23" } });
  assert.equal(segment.status, 206);
  assert.equal(segment.headers.get("content-range"), "bytes 20-23/24");
  assert.equal(await segment.text(), "0123");
  assert.equal(requests.at(-1)?.headers.get("range"), "bytes=20-23");
  assert.equal(requests.at(-1)?.headers.get("authorization"), jellyfinUserHeaders("safari-session", id).Authorization);

  await prisma.appUser.update({ where: { id }, data: { active: false } });
  assert.equal((await httpFetch(base + nativeUrl)).status, 403);
});

test("TV HLS negotiates tracks while preserving the web profile and reports Direct Play with exact resume", async (t) => {
  const id = "tv-progress";
  const itemId = "d".repeat(32);
  await prisma.appUser.create({ data: {
    id, username: id, passwordHash: "unused", jellyfinUserId: "jf-tv", jellyfinAccessToken: "tv-session",
  } });
  t.after(() => prisma.appUser.delete({ where: { id } }));
  const requests = mockJellyfin(t, ({ url }) => {
    if (new URL(url).pathname.endsWith("/PlaybackInfo")) return Response.json({
      PlaySessionId: "playback-session",
      MediaSources: [{
        Id: "source",
        TranscodingUrl: `/Videos/${itemId}/master.m3u8?tokenless=1&api_key=secret`,
        MediaStreams: [{ Index: 0, Type: "Video" }, { Index: 2, Type: "Audio", DisplayTitle: "Русский" },
          { Index: 3, Type: "Subtitle", Language: "eng" }],
      }],
    });
    if (url.includes("/Items/Resume?")) return Response.json({ Items: [{
      Id: itemId, Type: "Movie", Name: "Test", RunTimeTicks: 1_000_000_000,
      UserData: { PlaybackPositionTicks: 287_500_000 },
    }] });
    return noContent();
  });
  const ctx = { appUserId: id };
  const web = await getPlaybackPath(itemId, ctx);
  assert.equal(web.tracks, undefined);
  assert.equal(requests.at(-1)?.body?.EnableDirectPlay, undefined);
  const tv = await getPlaybackPath(itemId, ctx, { audioIndex: 2, subtitleIndex: -1 });
  assert.equal(tv.url, `/api/media/jellyfin/Videos/${itemId}/master.m3u8?tokenless=1`);
  assert.deepEqual(tv.tracks, [{ index: 2, type: "Audio", label: "Русский" }, { index: 3, type: "Subtitle", label: "eng" }]);
  assert.equal(requests.at(-1)?.body?.EnableDirectPlay, false);
  assert.equal(requests.at(-1)?.body?.AllowVideoStreamCopy, false);
  assert.equal(requests.at(-1)?.body?.AudioStreamIndex, 2);
  assert.equal(requests.at(-1)?.body?.SubtitleStreamIndex, -1);

  await reportPlaybackEvent("stop", { itemId, positionSeconds: 28.75, durationSeconds: 100, playMethod: "DirectPlay" }, ctx);
  assert.equal(requests.at(-2)?.body?.PlayMethod, "DirectPlay");
  assert.equal(requests.at(-1)?.body?.PlaybackPositionTicks, 287_500_000);
  const { getContinueWatching } = await import("../src/integrations/media.js");
  const [resume] = await getContinueWatching(ctx);
  assert.equal(resume.positionSeconds, 28.75);
  assert.equal(resume.positionPct, 29);
});

test("approved users provision on sign-in and an existing profile requires its own credentials to link", async (t) => {
  let acceptMismatched = false;
  const requests = mockJellyfin(t, ({ url, body }) => {
    if (url.endsWith("/Users")) return Response.json([{ Id: "existing", Name: "present" }]);
    if (url.endsWith("/Users/Me")) return Response.json({ Id: "existing", Name: "present" });
    if (url.endsWith("/New")) return Response.json({ Id: "created", Name: "applicant" });
    if (url.endsWith("/created")) return Response.json({ Policy: {} });
    if (url.endsWith("/Policy")) return noContent();
    if (body?.Username === "applicant") return Response.json({ User: { Id: "created", Name: "applicant" }, AccessToken: "applicant-session" });
    if (acceptMismatched) return Response.json({ User: { Id: "existing", Name: "present" }, AccessToken: "present-session" });
    return new Response(null, { status: 401 });
  });
  const pending = await createPendingUser({ username: "applicant", password: "app-password" });
  const approved = await approveUser(pending.id, "media");
  assert.equal(approved.jellyfinAuthStatus, "not_linked");
  assert.equal(requests.length, 0);
  await refreshUserJellyfinTokenOnLogin(await prisma.appUser.findUniqueOrThrow({ where: { id: pending.id } }), "app-password");
  assert.equal((await prisma.appUser.findUniqueOrThrow({ where: { id: pending.id } })).jellyfinAccessToken, "applicant-session");
  assert.match(requests.at(-1)?.headers.get("authorization") ?? "", new RegExp(`DeviceId="pultra-${pending.id}"`));

  const existing = await createUser({ username: "present", password: "different", role: "admin" });
  assert.equal(existing.jellyfinAuthStatus, "not_linked");
  assert.equal((await updateUser(existing.id, { jellyfinUserId: "existing" })).jellyfinAuthStatus, "needs_auth");
  await assert.rejects(updateUser(existing.id, { jellyfinPassword: "wrong" }), /не принял пароль/);
  acceptMismatched = true;
  assert.equal((await updateUser(existing.id, { jellyfinPassword: "real Jellyfin password" })).jellyfinAuthStatus, "token_ok");
  await refreshUserJellyfinTokenOnLogin(await prisma.appUser.findUniqueOrThrow({ where: { id: existing.id } }), "different");
  assert.equal(requests.at(-1)?.url, jellyfinRoot + "/Users/Me");
  assert.equal((await updateUser(existing.id, { jellyfinUserId: null, password: "new password" })).jellyfinAuthStatus, "not_linked");
  assert.ok(requests.every((request) => !request.url.endsWith("/Password")));
});

test("concurrent settings saves keep Jellyfin password changes in order", async (t) => {
  await prisma.appUser.create({ data: {
    id: "concurrent", username: "concurrent", passwordHash: "unused", jellyfinUserId: "jf-concurrent",
  } });
  t.after(() => prisma.appUser.delete({ where: { id: "concurrent" } }));
  const requests = mockJellyfin(t, ({ url }) => {
    if (url.endsWith("/Users")) return Response.json([{ Id: "jf-concurrent", Name: "concurrent" }]);
    if (url.endsWith("/Password")) return noContent();
    return Response.json({ User: { Id: "jf-concurrent", Name: "concurrent" }, AccessToken: "session" });
  });
  await Promise.all([
    updateUser("concurrent", { password: "first password" }),
    updateUser("concurrent", { password: "second password" }),
  ]);
  assert.deepEqual(requests.filter((request) => request.url.endsWith("/Password")).map((request) => request.body), [
    { NewPw: "first password" },
    { NewPw: "second password" },
  ]);
  assert.ok(await verifyUserCredentials("concurrent", "second password"));
});

test("grouped library scopes both bulk requests to the viewer and reuses the normal TMDB detail request", async t => {
  const id = "library-viewer";
  const jfId = "jf-library";
  const viewerToken = "library-viewer-session";
  await prisma.appUser.create({ data: { id, username: id, passwordHash: "unused",
    jellyfinUserId: jfId, jellyfinAccessToken: viewerToken } });
  t.after(() => prisma.appUser.delete({ where: { id } }));
  const previousTmdbKey = config.media.tmdb.apiKey;
  config.media.tmdb.apiKey = "fixture-tmdb-key";
  t.after(() => { config.media.tmdb.apiKey = previousTmdbKey; });

  let expectLegacy = false;
  let denied = 0;
  const requests = mockJellyfin(t, req => {
    const url = new URL(req.url);
    if (url.hostname === "api.themoviedb.org") {
      assert.equal(url.pathname, "/3/tv/812312");
      return Response.json({ id: 812312, name: "Animation fixture", original_language: "ja", origin_country: ["JP"],
        genres: [{ id: 16, name: "мультфильм" }] });
    }
    assert.equal(url.pathname, "/base/Items");
    assert.equal(url.searchParams.get("userId"), jfId);
    assert.equal(url.searchParams.get("Fields")?.includes("ProductionLocations"), !expectLegacy);
    assert.equal(req.headers.get("authorization"), expectLegacy ? serviceHeader : jellyfinUserHeaders(viewerToken, id).Authorization);
    if (url.searchParams.get("IncludeItemTypes") === "Series") {
      if (denied) return new Response(null, { status: denied });
      return Response.json({ Items: [{ Id: "s1", Name: "Series", Genres: [], ProviderIds: { Tmdb: "812312" } }] });
    }
    return Response.json({ Items: [{ Id: "m1", Name: "Movie", Genres: ["Comedy", "комедия", "Animation"],
      Tags: [], ProductionLocations: ["USA"], DateCreated: "2026-01-02" }] });
  });

  const { apiRouter } = await import("../src/api/index.js");
  const { jwtAuth } = await import("../src/middleware/jwtAuth.js");
  const app = express();
  app.use("/api", jwtAuth, apiRouter);
  const server = app.listen(0, "127.0.0.1");
  await once(server, "listening");
  t.after(() => new Promise<void>((resolve, reject) => server.close(e => e ? reject(e) : resolve())));
  const addr = server.address();
  assert.ok(addr && typeof addr !== "string");
  const base = `http://127.0.0.1:${addr.port}/api/media/library`;
  const headers = { Authorization: "Bearer " + jwt.sign({ uid: id, sub: id }, config.auth.jwtSecret) };
  const grouped = () => httpFetch(base + "?groups=1", { headers });
  assert.equal((await httpFetch(base + "?groups=1")).status, 401);
  assert.equal(requests.length, 0);
  const response = await grouped();
  assert.equal(response.status, 200);
  assert.match(response.headers.get("cache-control") ?? "", /no-store/);
  const list = await response.json() as Array<Record<string, unknown>>;
  assert.deepEqual(list.map(x => [x.id, x.genres, x.animationKind]), [
    ["s1", ["Мультфильм"], "anime"],
    ["m1", ["Комедия", "Мультфильм"], "animation"],
  ]);
  assert.equal(list[0].name, "Animation fixture");
  assert.equal(list[1].addedAt, "2026-01-02");
  assert.equal(requests.length, 3); // Two Jellyfin lists plus the pre-existing TMDB title lookup.
  expectLegacy = true;
  const legacy = await (await httpFetch(base, { headers })).json() as Array<Record<string, unknown>>;
  assert.deepEqual(legacy.map(x => x.id), ["s1", "m1"]);
  assert.ok(legacy.every(x => !("genres" in x) && !("animationKind" in x)));
  assert.equal(requests.length, 5); // TMDB detail reused from cache.
  expectLegacy = false;

  denied = 403;
  assert.equal((await grouped()).status, 403);
  denied = 401;
  const expired = await grouped();
  assert.equal(expired.status, 403);
  assert.equal((await expired.json() as {reason:string}).reason, "jellyfin_auth_required");
  assert.equal((await prisma.appUser.findUniqueOrThrow({ where: { id } })).jellyfinAccessToken, null);
  const before = requests.length;
  assert.equal((await grouped()).status, 403);
  const { getLibrary } = await import("../src/integrations/media.js");
  await assert.rejects(getLibrary({ appUserId: "app-token", allowFallback: true }, { groups: true }), JellyfinAuthRequired);
  await assert.rejects(getLibrary({ allowFallback: true }, { groups: true }), JellyfinAuthRequired);
  assert.equal(requests.length, before);
});
