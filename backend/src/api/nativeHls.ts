import { createHmac } from "node:crypto";
import { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";
import { Router } from "express";
import jwt from "jsonwebtoken";
import { config } from "../config.js";
import { JellyfinAuthRequired } from "../integrations/jellyfinUsers.js";
import { jellyfinProxy, videoProxyItem } from "../integrations/media.js";

const PROXY_PREFIX = "/api/media/jellyfin/";
const STREAM_PREFIX = "/api/media/hls/";
const signingKey = createHmac("sha256", config.auth.jwtSecret).update("pultra-native-hls").digest();

function videoItem(path: string) {
  return /\.(?:m3u8|ts|mp4|m4s|vtt|aac|mp3|jpg|jpeg|webp)$/i.test(path)
    ? videoProxyItem(path)?.toLowerCase()
    : undefined;
}

function removeUpstreamCredentials(url: URL) {
  for (const name of [...url.searchParams.keys()]) {
    if (/^(api_key|apikey|x-emby-token|access_token)$/i.test(name)) url.searchParams.delete(name);
  }
}

export function createNativeHlsUrl(playbackUrl: string, itemId: string, appUserId: string) {
  if (!playbackUrl.startsWith(PROXY_PREFIX)) return undefined;
  const url = new URL(playbackUrl, "http://localhost");
  const stream = url.pathname.slice(PROXY_PREFIX.length);
  if (!appUserId || videoItem(stream) !== itemId.toLowerCase()) return undefined;
  removeUpstreamCredentials(url);
  // This credential can only stream one title. The app and Jellyfin tokens stay off the URL.
  const ticket = jwt.sign({ itemId: itemId.toLowerCase() }, signingKey, {
    algorithm: "HS256", subject: appUserId, expiresIn: "8h",
  });
  return `${STREAM_PREFIX}${ticket}/${stream}${url.search}`;
}

function rewritePlaylist(playlist: string, subpath: string, ticket: string, itemId: string) {
  const jellyfin = new URL(config.media.jellyfin.url + "/");
  const base = new URL(subpath, jellyfin);
  const rewriteUri = (uri: string) => {
    const url = new URL(uri, base);
    const path = url.pathname.startsWith(jellyfin.pathname)
      ? url.pathname.slice(jellyfin.pathname.length)
      : url.pathname.slice(1);
    if (url.origin !== jellyfin.origin || videoItem(path) !== itemId) {
      throw new Error("Unexpected Jellyfin playlist URI");
    }
    removeUpstreamCredentials(url);
    return `${STREAM_PREFIX}${ticket}/${path}${url.search}`;
  };
  return playlist.split(/\r?\n/).map((line) => {
    if (!line.trim()) return line;
    if (!line.startsWith("#")) return rewriteUri(line.trim());
    return line.replace(/\bURI="([^"]+)"/g, (_match, uri: string) => `URI="${rewriteUri(uri)}"`);
  }).join("\n");
}

export const nativeHlsRouter = Router();

nativeHlsRouter.get("/:ticket/*", async (req, res) => {
  res.setHeader("cache-control", "private, no-store");
  const { ticket, 0: subpath } = req.params as Record<string, string>;
  const itemId = videoItem(subpath);
  let appUserId: string;
  try {
    const payload = jwt.verify(ticket, signingKey, { algorithms: ["HS256"] });
    if (!itemId || typeof payload === "string" || payload.itemId !== itemId || !payload.sub) {
      return res.status(401).end();
    }
    appUserId = payload.sub;
  } catch {
    return res.status(401).end();
  }

  const playlist = /\.m3u8$/i.test(subpath);
  try {
    const query = new URL(req.originalUrl, "http://localhost").searchParams;
    const range = playlist ? undefined : req.get("range");
    const upstream = await jellyfinProxy(subpath, query, { appUserId }, range);
    res.status(upstream.status);
    for (const name of playlist
      ? ["content-type"]
      : ["content-type", "content-range", "accept-ranges"]) {
      const value = upstream.headers.get(name);
      if (value) res.setHeader(name, value);
    }
    if (!upstream.ok || req.method === "HEAD" || !upstream.body) {
      if (upstream.ok && !playlist) {
        const length = upstream.headers.get("content-length");
        if (length) res.setHeader("content-length", length);
      }
      await upstream.body?.cancel();
      return res.end();
    }
    if (playlist) return res.send(rewritePlaylist(await upstream.text(), subpath, ticket, itemId));
    const length = upstream.headers.get("content-length");
    if (length && !upstream.headers.get("content-encoding")) res.setHeader("content-length", length);
    await pipeline(Readable.fromWeb(upstream.body), res);
  } catch (error) {
    if (res.destroyed) return;
    if (res.headersSent) return res.destroy();
    res.removeHeader("content-length");
    res.status(error instanceof JellyfinAuthRequired ? 403 : 502).end();
  }
});
