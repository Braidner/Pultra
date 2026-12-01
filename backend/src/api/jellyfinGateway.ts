import { Router, type Request, type Response as ExpressResponse } from "express";
import { request as httpRequest, type IncomingMessage, type OutgoingHttpHeaders, type Server } from "node:http";
import { request as httpsRequest } from "node:https";
import { Readable, type Duplex } from "node:stream";
import { pipeline } from "node:stream/promises";
import { fetch, Headers, type Response as FetchResponse } from "undici";
import { config } from "../config.js";
import { log } from "../logger.js";

const HOP_BY_HOP_HEADERS = [
  "connection", "keep-alive", "proxy-authenticate", "proxy-authorization",
  "te", "trailer", "transfer-encoding", "upgrade",
];
const HEADER_TIMEOUT_MS = 120_000;

function hopByHopHeaders(connection: string | null | undefined) {
  return new Set([
    ...HOP_BY_HOP_HEADERS,
    ...(connection ?? "").split(",").map((name) => name.trim().toLowerCase()),
  ]);
}

function gatewayTarget(originalUrl: string, basePath: string, upstreamBase: string) {
  const suffix = originalUrl.slice(basePath.length);
  return new URL(upstreamBase + (suffix.startsWith("/") ? suffix : `/${suffix}`));
}

export function createJellyfinGatewayRouter(headersTimeoutMs = HEADER_TIMEOUT_MS) {
  const router = Router();
  router.all("*", async (req, res) => {
    const upstreamBase = config.media.jellyfin.url;
    if (!upstreamBase) {
      return res.status(503).json({ configured: false, error: "Jellyfin не настроен" });
    }

    const abort = new AbortController();
    const cancel = () => { if (!res.writableFinished) abort.abort(); };
    res.once("close", cancel);
    try {
      const target = gatewayTarget(req.originalUrl, req.baseUrl, upstreamBase);
      const body = hasBody(req) ? req : undefined;
      const headers = forwardedHeaders(req);
      // Undici sets the framing for an empty request itself.
      if (!body) headers.delete("content-length");
      const timer = setTimeout(() => abort.abort(), headersTimeoutMs);
      const upstream = await fetch(target, {
        method: req.method,
        headers,
        ...(body ? { body, duplex: "half" as const } : {}),
        redirect: "manual",
        signal: abort.signal,
      }).finally(() => clearTimeout(timer));
      await sendUpstreamResponse(req, res, upstream, target, upstreamBase);
    } catch {
      if (res.destroyed) return;
      // Jellyfin clients may send access tokens in the URL.
      log.warn("jellyfin-gateway", `Jellyfin upstream failed for ${req.method}`);
      if (!res.headersSent) {
        res.status(502).json({ error: "Шлюз не получил ответ от Jellyfin" });
      } else {
        res.destroy();
      }
    } finally {
      res.off("close", cancel);
    }
  });
  return router;
}

export const jellyfinGatewayRouter = createJellyfinGatewayRouter();

function forwardedHeaders(req: IncomingMessage): Headers {
  const blocked = hopByHopHeaders(req.headers.connection);
  blocked.add("host");
  const headers = new Headers();
  for (const [name, value] of Object.entries(req.headers)) {
    if (blocked.has(name) || value == null) continue;
    for (const entry of Array.isArray(value) ? value : [value]) headers.append(name, entry);
  }
  // Avoid compressed responses so unchanged bodies retain their Content-Length.
  headers.set("accept-encoding", "identity");
  return headers;
}

function hasBody(req: Request): boolean {
  return req.method !== "GET" && req.method !== "HEAD"
    && (Number(req.headers["content-length"]) > 0 || req.headers["transfer-encoding"] != null);
}

async function sendUpstreamResponse(
  req: Request,
  res: ExpressResponse,
  upstream: FetchResponse,
  target: URL,
  upstreamBase: string,
): Promise<void> {
  const contentType = (upstream.headers.get("content-type") ?? "").split(";")[0].trim().toLowerCase();
  const isJson = contentType === "application/json" || contentType.endsWith("+json");
  const rewrite = upstream.status === 200 && upstream.body != null && req.method !== "HEAD"
    && (isJson || contentType === "application/x-mpegurl" || contentType === "application/vnd.apple.mpegurl"
      || contentType.startsWith("text/"));
  const blocked = hopByHopHeaders(upstream.headers.get("connection"));
  const decoded = upstream.body != null && upstream.headers.has("content-encoding");
  const gatewayBase = externalGatewayBase(req);
  let text: string | undefined;
  if (rewrite) {
    text = (await upstream.text()).replaceAll(upstreamBase, () => gatewayBase);
    if (isJson && /^\/System\/Info\/Public\/?$/i.test(req.path)) {
      const publicInfo = JSON.parse(text);
      if (typeof publicInfo?.LocalAddress === "string") publicInfo.LocalAddress = gatewayBase;
      text = JSON.stringify(publicInfo);
    }
  }

  res.status(upstream.status);
  upstream.headers.forEach((value, name) => {
    if (blocked.has(name) || name === "set-cookie") return;
    if ((rewrite || decoded) && ["content-length", "content-encoding", "etag", "last-modified"].includes(name)) return;
    if (name === "location") value = rewriteLocation(value, target, upstreamBase, gatewayBase);
    res.append(name, value);
  });
  if (!blocked.has("set-cookie")) {
    for (const cookie of upstream.headers.getSetCookie()) res.append("Set-Cookie", cookie);
  }

  if (req.method === "HEAD" || !upstream.body) {
    res.end();
  } else if (text !== undefined) {
    res.end(text);
  } else {
    await pipeline(Readable.fromWeb(upstream.body), res);
  }
}

function rewriteLocation(value: string, target: URL, upstreamBase: string, gatewayBase: string) {
  let location: URL;
  try {
    location = new URL(value, target);
  } catch {
    return value;
  }
  const external = new URL(gatewayBase);
  if (location.origin === external.origin) {
    if (location.pathname === external.pathname || location.pathname.startsWith(`${external.pathname}/`)) {
      return location.href;
    }
  } else if (location.origin !== target.origin) {
    return value;
  }
  const basePath = new URL(upstreamBase).pathname.replace(/\/+$/, "");
  const path = basePath && (location.pathname === basePath || location.pathname.startsWith(`${basePath}/`))
    ? location.pathname.slice(basePath.length)
    : location.pathname;
  return `${gatewayBase}${path}${location.search}${location.hash}`;
}

function externalGatewayBase(req: Request): string {
  const protocol = String(req.headers["x-forwarded-proto"] ?? "").split(",")[0].trim().toLowerCase();
  const scheme = protocol === "http" || protocol === "https" ? protocol : req.protocol;
  const host = req.get("host") ?? `localhost:${config.backendPort}`;
  return `${scheme}://${host}${req.baseUrl}`;
}

export function attachJellyfinGatewayUpgrade(server: Server): void {
  server.on("upgrade", (req, client, head) => {
    const url = req.url ?? "";
    if (!/^\/jf\/socket\/?$/i.test(url.split("?")[0]) || req.headers.upgrade?.toLowerCase() !== "websocket") {
      return rejectUpgrade(client, 404, "Not Found");
    }
    const upstreamBase = config.media.jellyfin.url;
    if (!upstreamBase) return rejectUpgrade(client, 503, "Service Unavailable");

    let target: URL;
    try {
      target = gatewayTarget(url, "/jf", upstreamBase);
      if (target.protocol !== "http:" && target.protocol !== "https:") throw new Error("Unsupported protocol");
    } catch {
      return rejectUpgrade(client, 502, "Bad Gateway");
    }

    const headers: OutgoingHttpHeaders = Object.fromEntries(forwardedHeaders(req));
    headers.connection = "Upgrade";
    headers.upgrade = "websocket";
    const upstream = (target.protocol === "https:" ? httpsRequest : httpRequest)(target, {
      method: req.method, headers, agent: false,
    });

    const timer = setTimeout(() => upstream.destroy(new Error("Jellyfin WebSocket handshake timed out")), HEADER_TIMEOUT_MS);
    const cancel = () => upstream.destroy();
    client.once("close", cancel);
    client.once("error", cancel);

    upstream.once("error", () => {
      clearTimeout(timer);
      rejectUpgrade(client, 502, "Bad Gateway");
    });
    upstream.once("close", () => clearTimeout(timer));
    upstream.once("response", (response) => {
      clearTimeout(timer);
      response.resume();
      rejectUpgrade(client, response.statusCode ?? 502, response.statusMessage ?? "Bad Gateway");
    });
    upstream.once("upgrade", (response, peer, upstreamHead) => {
      clearTimeout(timer);
      client.off("close", cancel);
      client.off("error", cancel);
      client.on("close", () => peer.destroy());
      client.on("error", () => peer.destroy());
      peer.on("close", () => client.destroy());
      peer.on("error", () => client.destroy());
      if (client.destroyed) {
        peer.destroy();
        return;
      }

      const lines = [`HTTP/1.1 101 ${response.statusMessage ?? "Switching Protocols"}`];
      for (let i = 0; i < response.rawHeaders.length; i += 2) {
        lines.push(`${response.rawHeaders[i]}: ${response.rawHeaders[i + 1]}`);
      }
      client.write(lines.join("\r\n") + "\r\n\r\n");
      if (upstreamHead.length) client.write(upstreamHead);
      if (head.length) peer.write(head);
      client.pipe(peer);
      peer.pipe(client);
    });
    upstream.end();
  });
}

function rejectUpgrade(socket: Duplex, status: number, message: string): void {
  if (!socket.destroyed && socket.writable) {
    socket.end(`HTTP/1.1 ${status} ${message}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`);
  }
}
