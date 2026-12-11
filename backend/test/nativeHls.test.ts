import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import path from "node:path";
import test from "node:test";
import express from "express";
import jwt from "jsonwebtoken";

async function listen(server: Server) {
  await new Promise<void>(resolve => server.listen(0, "127.0.0.1", resolve));
  return `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
}

test("native HLS serves the selected user's playlists and segments with an item-scoped grant", async t => {
  const itemId = "abcdef1234564abc8def123456789abc";
  const upstreamId = "ABCDEF12-3456-4ABC-8DEF-123456789ABC";
  const otherId = "2".repeat(32);
  const prefix = `/Videos/${itemId}/`;
  const tempDir = mkdtempSync(path.join(tmpdir(), "pultra-native-hls-"));
  const db = path.join(tempDir, "test.db");
  t.after(() => rmSync(tempDir, { recursive: true, force: true }));
  const migrations = new URL("../prisma/migrations/", import.meta.url);
  const migrationDirs = readdirSync(migrations, { withFileTypes: true }).filter(d => d.isDirectory());
  const sql = migrationDirs.map(d => d.name).sort().map(name =>
    readFileSync(new URL(`${name}/migration.sql`, migrations), "utf8")
  ).join("\n");
  execFileSync("sqlite3", [db], { input: sql });

  const upstreamRequests: string[] = [];
  let variantURI = `/videos/${upstreamId.toLowerCase()}/main.m3u8`;
  const upstream = createServer((req, res) => {
    const url = new URL(req.url!, "http://fixture");
    upstreamRequests.push(url.pathname);
    // Refuse the service credential. Every PlaybackInfo, authorization and transport
    // request for this login must use the linked user's Jellyfin credential.
    if (!req.headers.authorization?.includes('Token="fixture-viewer"') || url.searchParams.has("api_key")) {
      return res.writeHead(403).end();
    }
    if (url.pathname === `/Items/${itemId}/PlaybackInfo` && req.method === "POST") {
      return res.end(JSON.stringify({ MediaSources: [{ Id: itemId,
        TranscodingUrl: `/Videos/${upstreamId}/master.m3u8?api_key=fixture-upstream` }] }));
    }
    if (url.pathname === `/Items/${itemId}`) {
      return res.end(JSON.stringify({ MediaType: "Video", PlayAccess: "Full" }));
    }
    if (url.pathname === prefix + "master.m3u8" || url.pathname === prefix + "main.m3u8") {
      const next = url.pathname.endsWith("master.m3u8") ? variantURI : "0.ts";
      return res.writeHead(200, { "content-type": "application/vnd.apple.mpegurl" })
        .end("#EXTM3U\n" + next + "?api_key=fixture-upstream\n");
    }
    if (url.pathname === prefix + "0.ts") {
      if (req.headers.range === "bytes=0-2") {
        return res.writeHead(206, { "content-range": "bytes 0-2/7", "accept-ranges": "bytes" }).end("seg");
      }
      return res.writeHead(200, { "content-type": "video/mp2t" }).end("segment");
    }
    res.writeHead(404).end();
  });
  process.env.DATABASE_URL = `file:${db}`;
  process.env.ENV_FILE_PATH = path.join(tempDir, "no-overrides");
  process.env.JELLYFIN_URL = await listen(upstream);
  process.env.JELLYFIN_API_KEY = "fixture-service-account";
  process.env.JWT_SECRET = "fixture-login-secret";
  t.after(() => { upstream.closeAllConnections(); upstream.close(); });

  const { prisma } = await import("../src/db/client.js");
  t.after(() => prisma.$disconnect());
  await prisma.appUser.create({ data: { id: "viewer", username: "viewer", passwordHash: "unused",
    jellyfinUserId: "fixture-user-id", jellyfinAccessToken: "fixture-viewer" } });
  const { cookieHlsRouter, nativeHlsRouter } = await import("../src/api/nativeHls.js");
  const { nativeHlsUser } = await import("../src/api/nativeHlsCookie.js");
  const { jwtAuth } = await import("../src/middleware/jwtAuth.js");
  const { apiRouter } = await import("../src/api/index.js");
  const app = express();
  app.use("/api/media/jellyfin", cookieHlsRouter);
  app.use("/api/media/hls", nativeHlsRouter);
  app.use("/api", jwtAuth, apiRouter);
  const server = createServer(app);
  const origin = await listen(server);
  t.after(() => { server.closeAllConnections(); server.close(); });

  const loginExp = Math.floor(Date.now() / 1000) + 300;
  const token = jwt.sign({ uid: "viewer", exp: loginExp }, process.env.JWT_SECRET);
  const playURL = origin + "/api/media/play/" + itemId;
  const nativePlay = (login: string) => fetch(playURL, {
    headers: { Authorization: "Bearer " + login, "X-Pultra-Native-HLS": "1" },
  });
  const legacy = await fetch(playURL, { headers: { authorization: "Bearer " + token } });
  assert.equal(legacy.status, 200);
  assert.equal(legacy.headers.has("set-cookie"), false);
  assert.equal(new URL((await legacy.json()).url, origin).pathname, `/api/media/jellyfin/Videos/${upstreamId}/master.m3u8`);
  const safari = await fetch(playURL + "?native=1", { headers: { authorization: "Bearer " + token } });
  assert.equal(safari.headers.has("set-cookie"), false);
  const safariURL = (await safari.json()).nativeUrl;
  assert.ok(safariURL.startsWith("/api/media/hls/"));
  const safariManifest = await fetch(origin + safariURL);
  assert.equal(safariManifest.status, 200);
  const safariVariant = (await safariManifest.text()).split("\n")[1];
  assert.ok(safariVariant.endsWith(prefix + "main.m3u8"));
  const safariSegment = (await (await fetch(origin + safariVariant)).text()).split("\n")[1];
  assert.ok(safariSegment.endsWith(prefix + "0.ts"));
  const safariRange = await fetch(origin + safariSegment, { headers: { range: "bytes=0-2" } });
  assert.equal(safariRange.status, 206);
  assert.equal(await safariRange.text(), "seg");
  assert.equal((await fetch(origin + safariSegment.replace(itemId, otherId))).status, 401);
  const play = await nativePlay(token);
  assert.equal(play.status, 200);
  const manifest = origin + (await play.json()).url;
  assert.equal(new URL(manifest).pathname, "/api/media/jellyfin" + prefix + "master.m3u8");
  const rawCookie = play.headers.get("set-cookie")!;
  assert.match(rawCookie, /HttpOnly/);
  assert.match(rawCookie, /SameSite=Strict/);
  assert.ok(rawCookie.includes("Path=/api/media/jellyfin" + prefix));
  const cookie = rawCookie.split(";")[0];
  const options = { headers: { cookie } };
  assert.equal(nativeHlsUser(cookie, prefix.slice(1) + "0.ts", loginExp * 1000 + 1), undefined);

  assert.equal((await fetch(manifest)).status, 401);
  const master = await fetch(manifest, options);
  assert.equal(master.status, 200);
  assert.equal(await master.text(), "#EXTM3U\n/api/media/jellyfin" + prefix + "main.m3u8\n");
  const variant = await fetch(new URL("main.m3u8", manifest), options);
  assert.equal(await variant.text(), "#EXTM3U\n/api/media/jellyfin" + prefix + "0.ts\n");
  const segmentURL = new URL("0.ts", manifest);
  assert.equal(await (await fetch(segmentURL, options)).text(), "segment");

  const part = await fetch(segmentURL, { headers: { cookie, range: "bytes=0-2" } });
  assert.equal(part.status, 206);
  assert.equal(part.headers.get("content-range"), "bytes 0-2/7");
  assert.equal(await part.text(), "seg");

  const correctVariant = variantURI;
  for (const unsupported of [`/Videos/${otherId}/main.m3u8`, `https://example.invalid/Videos/${itemId}/main.m3u8`]) {
    variantURI = unsupported;
    assert.equal((await fetch(manifest, options)).status, 502);
    assert.equal((await fetch(origin + safariURL)).status, 502);
  }
  variantURI = correctVariant;

  const secondLogin = jwt.sign({ uid: "viewer", exp: loginExp, jti: "another-login" }, process.env.JWT_SECRET);
  const second = await nativePlay(secondLogin);
  const secondCookie = second.headers.get("set-cookie")!.split(";")[0];
  const secondOptions = { headers: { cookie: secondCookie } };
  const logout = origin + "/api/media/playback/logout";
  assert.equal((await fetch(logout, { ...options, method: "POST" })).status, 401);
  assert.equal((await fetch(logout, { method: "POST", headers: { authorization: "Bearer " + token } })).status, 204);
  assert.equal((await fetch(segmentURL, options)).status, 401);
  assert.equal((await nativePlay(token)).headers.has("set-cookie"), false);
  assert.equal(await (await fetch(segmentURL, secondOptions)).text(), "segment");

  const allowedRequestCount = upstreamRequests.length;
  assert.equal((await fetch(manifest.replace(itemId, otherId), secondOptions)).status, 401);
  assert.equal((await fetch(origin + "/api/media/library", secondOptions)).status, 401);
  assert.equal((await fetch(segmentURL, { ...secondOptions, method: "POST" })).status, 401);
  await prisma.appUser.update({ where: { id: "viewer" }, data: { jellyfinAccessToken: null } });
  assert.equal((await fetch(segmentURL, secondOptions)).status, 401);
  await prisma.appUser.update({ where: { id: "viewer" }, data: { active: false, jellyfinAccessToken: "fixture-viewer" } });
  assert.equal((await fetch(segmentURL, secondOptions)).status, 401);
  assert.equal(upstreamRequests.length, allowedRequestCount);
});
