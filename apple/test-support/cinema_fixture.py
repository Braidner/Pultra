"""Disposable loopback Pultra server for the iOS playback regression test."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit
import json
import sys

directory = Path(sys.argv[1])
movie = "1" * 32
title = "Проверочный фильм"
offline_movie = "2" * 32
video_prefix = "/api/media/jellyfin/videos/"
offline_blocked = False
discovery = dict(kind="movie", tmdbId=7, title=title, year=2026, overview="Тестовый фильм.")
library = dict(id=movie, name=title, type="Movie", year=2026, genres=["Драма"], tmdbId=7, played=False)


class API(BaseHTTPRequestHandler):
    def reply(self, data, mime="application/json", headers=None):
        data = data if isinstance(data, bytes) else json.dumps(data).encode()
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(data)))
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(data)

    def authenticated(self):
        if self.headers.get("Authorization") in {"Bearer fixture", "Bearer offline-fixture"}:
            return True
        self.send_error(401)
        return False

    def do_POST(self):
        global offline_blocked
        if self.path in {"/test/offline/disable", "/test/offline/enable"}:
            offline_blocked = self.path.endswith("/disable")
            self.reply({})
            return
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or "{}")
        if self.path == "/api/auth/login" and body == dict(username="tester", password="cinema-test"):
            self.reply(dict(token="fixture"))
        elif self.authenticated():
            if self.path.startswith("/api/media/playback/"):
                self.reply({})
            else:
                self.send_error(404)

    def do_GET(self):
        path = urlsplit(self.path).path
        if offline_blocked and offline_movie in path:
            self.send_error(503)
            return
        parts = path.split("/")
        if path.startswith(video_prefix) and len(parts) == 7 and parts[5] in {movie, offline_movie}:
            name = parts[6]
            if self.headers.get("Cookie") != "pultra_hls=fixture":
                self.send_error(403)
            elif name == "master.m3u8":
                self.reply(b"#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=720000,RESOLUTION=320x180\nstream.m3u8\n",
                           "application/vnd.apple.mpegurl")
            elif name in {p.name for p in directory.glob("part*.ts")} | {"stream.m3u8"}:
                mime = "application/vnd.apple.mpegurl" if name.endswith(".m3u8") else "video/MP2T"
                self.reply((directory / name).read_bytes(), mime)
            else:
                self.send_error(404)
            return
        if path == "/api/poster":
            self.send_error(404)
            return
        if not self.authenticated():
            return
        if path in {f"/api/media/play/{movie}", f"/api/media/play/{offline_movie}"}:
            hls = video_prefix + path.rsplit("/", 1)[1] + "/"
            self.reply(dict(url=hls + "master.m3u8", linked=True),
                       headers={"Set-Cookie": f"pultra_hls=fixture; Path={hls}; HttpOnly"})
            return
        routes = {
            "/api/auth/me": dict(username="tester"),
            "/api/media/library": [library],
            "/api/media/continue": [],
            "/api/media/preferences": [],
            "/api/media/discover/because": [],
            "/api/media/tmdb/search": [discovery],
            "/api/media/discover/similar/movie/7": [dict(discovery, tmdbId=8, title="Другой фильм")],
            "/api/media/discover/similar/movie/8": [],
            "/api/media/discover/detail/movie/8": dict(jellyfinId="", title="Другой фильм", genres=["Драма"],
                                                       overview="Сюжет второго фильма."),
            "/api/media/discover/detail/movie/7": dict(jellyfinId=movie, title=title, genres=library["genres"]),
            "/api/media/discover/rails": dict(configured=True, hero=discovery,
                                              genres=dict(movie=[], series=[]), rails=[]),
            f"/api/media/detail/movie/{movie}": dict(jellyfinId=movie, title=title,
                                                     genres=library["genres"], tmdbId=7, overview="Сюжет первого фильма.", hasFile=True),
        }
        if path in routes:
            self.reply(routes[path])
        else:
            self.send_error(404)


server = ThreadingHTTPServer(("127.0.0.1", 0), API)
(directory / "port").write_text(str(server.server_port))
server.serve_forever()
