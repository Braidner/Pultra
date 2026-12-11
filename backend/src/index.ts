import express from "express";
import cors from "cors";
import { config } from "./config.js";
import { apiRouter } from "./api/index.js";
import { authRouter } from "./api/auth.js";
import { musicTasteRouter } from "./api/musicTaste.js";
import { versionRouter } from "./api/version.js";
import { posterRouter } from "./api/poster.js";
import { attachJellyfinGatewayUpgrade, jellyfinGatewayRouter } from "./api/jellyfinGateway.js";
import { torrserverStreamRouter } from "./api/torrserverStream.js";
import { jellyfinDownloadRouter } from "./api/jellyfinDownload.js";
import { nativeHlsRouter, cookieHlsRouter } from "./api/nativeHls.js";
import { musicLibraryRouter, musicStreamRouter } from "./api/musicLibrary.js";
import { jwtAuth } from "./middleware/jwtAuth.js";
import { mcpRouter } from "./mcp/handler.js";
import { startSampler } from "./sampler.js";
import { startMusicDownloadMonitor } from "./integrations/musicReleases.js";
import { startPosterCacheCleanup } from "./integrations/posterCache.js";

const app = express();
// Native Jellyfin clients send their own credentials and request bodies.
app.use("/jf", jellyfinGatewayRouter);
app.use(cors());
// Authenticate before parsing a potentially large playlist import.
app.use("/api/music/taste", jwtAuth, musicTasteRouter);
app.use(express.json());

// Healthcheck (без авторизации — для docker/uptime).
app.get("/healthz", (_req, res) => {
  res.json({
    ok: true,
    service: "pultra-backend",
    integrations: {
      gitlab: config.gitlab.configured,
      homeAssistant: config.hass.configured,
      weather: config.weather.configured,
      caldav: config.caldav.configured,
    },
  });
});

// Public: login, version (no token required)
app.use("/api/auth", authRouter);
app.use("/api/version", versionRouter);
// Постер-прокси: <img> не может слать bearer → маршрут публичный (LAN-only),
// но жёстко ограничен по источнику (анти-SSRF). Вынесен из-под jwtAuth.
app.use("/api/poster", posterRouter);
// TorrServer видеопоток: <video> не шлёт bearer → публичный (LAN-only) + анти-SSRF.
// Монтируется ДО jwtAuth, чтобы перехватить /api/media/torrserver/stream.
app.use("/api/media/torrserver/stream", torrserverStreamRouter);
// Download ticket already authorizes one library file; route streams it without
// putting the user's JWT into a URL.
app.use("/api/media/file", jellyfinDownloadRouter);
app.use("/api/media/hls", nativeHlsRouter);
app.use("/api/media/jellyfin", cookieHlsRouter);
app.use("/api/music/stream", musicStreamRouter);

// All other /api routes require valid JWT
app.use("/api", jwtAuth);
app.use("/api/music", musicLibraryRouter);
app.use("/api", apiRouter);

// MCP Streamable HTTP — own auth + Origin guard inside mcpRouter
app.use("/mcp", mcpRouter);

const server = app.listen(config.backendPort, () => {
  console.log(
    `[pultra] backend listening on :${config.backendPort} (${config.nodeEnv})`,
  );
  startSampler();
  startMusicDownloadMonitor();
  startPosterCacheCleanup();
});
attachJellyfinGatewayUpgrade(server);
