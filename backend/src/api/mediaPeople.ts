import { Router, type Response } from "express";
import { config } from "../config.js";
import { TmdbHttpError, tmdbPerson, tmdbTitleCast } from "../integrations/tmdb.js";

export const mediaPeopleRouter = Router();

function providerId(value: string): number | null {
  if (!/^[1-9]\d*$/.test(value)) return null;
  const id = Number(value);
  return Number.isSafeInteger(id) ? id : null;
}

function providerFailure(res: Response, err: unknown) {
  if (err instanceof TmdbHttpError && err.status === 404) return res.status(404).json({ error: "not found" });
  return res.status(502).json({ error: "Не удалось получить данные TMDB" });
}

mediaPeopleRouter.get("/cast/:kind/:id", async (req, res) => {
  const { kind } = req.params;
  const id = providerId(req.params.id);
  const idType = req.query.idType ?? "tmdb";
  if (!id || (kind !== "movie" && kind !== "series") || !(idType === "tmdb" || (kind === "series" && idType === "tvdb"))) {
    return res.status(400).json({ error: "invalid title identifier" });
  }
  if (!config.media.tmdb.configured) return res.json({ configured: false, cast: [] });
  try {
    const cast = await tmdbTitleCast(kind, id, idType);
    if (cast === null) return res.status(404).json({ error: "not found" });
    return res.json({ configured: true, cast });
  } catch (err) {
    return providerFailure(res, err);
  }
});

mediaPeopleRouter.get("/person/:id", async (req, res) => {
  const id = providerId(req.params.id);
  if (!id) return res.status(400).json({ error: "invalid person identifier" });
  if (!config.media.tmdb.configured) return res.status(503).json({ configured: false });
  try {
    return res.json(await tmdbPerson(id));
  } catch (err) {
    return providerFailure(res, err);
  }
});
