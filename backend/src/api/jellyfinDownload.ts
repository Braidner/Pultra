import { randomBytes } from "node:crypto";
import { Readable } from "node:stream";
import { Router } from "express";
import { config } from "../config.js";
import { jellyfinDownload, type MediaUserContext } from "../integrations/media.js";
import { JellyfinAuthRequired } from "../integrations/jellyfinUsers.js";

const TICKET_TTL_MS = 15 * 60_000;
const tickets = new Map<string, { itemId: string; user: MediaUserContext; expiresAt: number }>();

function cleanExpiredTickets(now: number): void {
  for (const [ticket, entry] of tickets) {
    if (entry.expiresAt <= now) tickets.delete(ticket);
  }
}

export function createJellyfinDownloadTicket(itemId: string, user: MediaUserContext, now = Date.now()): string {
  if (!/^[a-f0-9-]{16,64}$/i.test(itemId)) throw new Error("invalid Jellyfin item id");
  cleanExpiredTickets(now);
  const ticket = randomBytes(24).toString("hex");
  tickets.set(ticket, { itemId, user, expiresAt: now + TICKET_TTL_MS });
  return ticket;
}

export function resolveJellyfinDownloadTicket(ticket: string, now = Date.now()) {
  cleanExpiredTickets(now);
  return tickets.get(ticket);
}

export const jellyfinDownloadRouter = Router();

jellyfinDownloadRouter.get("/:ticket", async (req, res) => {
  if (!config.media.jellyfin.configured) return res.status(503).end();
  const ticket = String(req.params.ticket ?? "");
  if (!/^[a-f0-9]{48}$/.test(ticket)) return res.status(404).end();
  const entry = resolveJellyfinDownloadTicket(ticket);
  if (!entry) return res.status(404).end("download link expired");

  try {
    const range = typeof req.headers.range === "string" ? req.headers.range : undefined;
    const upstream = await jellyfinDownload(entry.itemId, range, entry.user);
    res.status(upstream.status);
    for (const header of [
      "content-type",
      "content-length",
      "content-range",
      "content-disposition",
      "accept-ranges",
      "etag",
      "last-modified",
    ]) {
      const value = upstream.headers.get(header);
      if (value) res.setHeader(header, value);
    }
    res.setHeader("cache-control", "private, no-store");
    if (!res.getHeader("accept-ranges")) res.setHeader("accept-ranges", "bytes");
    if (!res.getHeader("content-disposition")) res.setHeader("content-disposition", "attachment");
    if (!upstream.body) return res.end();
    Readable.fromWeb(upstream.body as Parameters<typeof Readable.fromWeb>[0]).pipe(res);
  } catch (error) {
    if (error instanceof JellyfinAuthRequired) return res.status(403).end(error.message);
    if (!res.headersSent) res.status(502).end(String(error));
  }
});
