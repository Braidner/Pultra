import { createHash, randomBytes } from "node:crypto";
import type { Request, Response } from "express";
import { videoProxyItem } from "../integrations/media.js";

const prefix = "/api/media/jellyfin/";
const cookieName = "pultra_hls";
const maxAgeMs = 6 * 60 * 60_000;
const grants = new Map<string, { userId: string; login: string; itemId: string; expires: number }>();
const revokedLogins = new Map<string, number>();

function bearerFingerprint(req: Request): string {
  // These routes have already passed jwtAuth. Keep only a digest in the grant store.
  return createHash("sha256").update(req.get("authorization")!).digest("hex");
}

export function revokeNativeHlsGrants(req: Request, res: Response) {
  const expires: number | undefined = res.locals.loginExpires;
  if (expires) {
    const login = bearerFingerprint(req);
    for (const [token, grant] of grants) if (grant.login === login) grants.delete(token);
    const now = Date.now();
    for (const [session, until] of revokedLogins) if (until <= now) revokedLogins.delete(session);
    // A slow, already-authorized PlaybackInfo response must not issue a fresh grant after logout.
    if (revokedLogins.size >= 4096) revokedLogins.delete(revokedLogins.keys().next().value!);
    revokedLogins.set(login, expires);
  }
  res.set("cache-control", "no-store").status(204).end();
}

// AVPlayer and native WebKit HLS fetch nested playlists and segments themselves.
// Give them a capability only for this item's transport, bounded by the login lifetime.
export function setNativeHlsCookie(req: Request, res: Response, itemId: string, playbackURL: string) {
  if (req.get("X-Pultra-Native-HLS") !== "1") return;
  const userId: string | undefined = res.locals.user?.id;
  const loginExpires: number | undefined = res.locals.loginExpires;
  const now = Date.now();
  if (!userId || !loginExpires || loginExpires <= now || !playbackURL.startsWith(prefix)) return;
  const login = bearerFingerprint(req);
  if ((revokedLogins.get(login) ?? 0) > now) return;
  const path = playbackURL.slice(prefix.length).split("?")[0];
  if (videoProxyItem(path)?.toLowerCase() !== itemId.toLowerCase()) return;
  const ttl = Math.min(maxAgeMs, loginExpires - now);
  for (const [key, grant] of grants) if (grant.expires <= now) grants.delete(key);
  if (grants.size >= 4096) grants.delete(grants.keys().next().value!);
  const token = randomBytes(32).toString("hex");
  grants.set(token, { userId, login, itemId: itemId.toLowerCase(), expires: now + ttl });
  res.cookie(cookieName, token, {
    path: prefix + path.split("/").slice(0, 2).join("/") + "/",
    httpOnly: true, sameSite: "strict", secure: req.secure || req.get("x-forwarded-proto") === "https",
    maxAge: ttl,
  });
}

export function nativeHlsUser(cookie: string, path: string, now = Date.now()): string | undefined {
  const itemId = videoProxyItem(path)?.toLowerCase();
  if (!itemId) return;
  for (const field of cookie.split(";")) {
    const [name, token] = field.trim().split("=");
    if (name !== cookieName) continue;
    const grant = grants.get(token);
    if (grant && grant.itemId === itemId && grant.expires > now) return grant.userId;
  }
}
