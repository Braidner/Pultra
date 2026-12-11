"""Disposable loopback Pultra server for the iOS playback regression test."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
import base64
import hashlib
import hmac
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


def b64(value):
    return base64.urlsafe_b64encode(value).rstrip(b"=").decode()


def native_path(item):
    header = b64(b'{"alg":"HS256","typ":"JWT"}')
    claims = b64(json.dumps({"itemId": item, "sub": "fixture-user"}).encode())
    payload = header + "." + claims
    signature = b64(hmac.new(b"test-fixture-only", payload.encode(), hashlib.sha256).digest())
    return f"/api/media/hls/{payload}.{signature}/Videos/{item}/"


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
        credentialed = native_path(offline_movie)
        cookie_path = video_prefix + movie + "/"
        if path.startswith(credentialed) or path.startswith(cookie_path):
            native = path.startswith(credentialed)
            prefix = credentialed if native else cookie_path
            name = path[len(prefix):]
            if self.headers.get("Authorization") or (not native and self.headers.get("Cookie") != "pultra_hls=fixture"):
                self.send_error(403)
            elif name == "master.m3u8":
                manifest = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=720000,RESOLUTION=320x180\n" + prefix + "stream.m3u8\n"
                self.reply(manifest.encode(), "application/vnd.apple.mpegurl")
            elif name == "stream.m3u8":
                lines = (directory / name).read_text().splitlines()
                content = "\n".join(prefix + line if line.endswith(".ts") else line for line in lines)
                self.reply((content + "\n").encode(), "application/vnd.apple.mpegurl")
            elif name in {p.name for p in directory.glob("part*.ts")}:
                self.reply((directory / name).read_bytes(), "video/MP2T")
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
            grant = dict(url=hls + "master.m3u8", linked=True)
            if parse_qs(urlsplit(self.path).query).get("native") == ["1"]:
                grant["nativeUrl"] = native_path(path.rsplit("/", 1)[1]) + "master.m3u8"
            self.reply(grant, headers={"Set-Cookie": f"pultra_hls=fixture; Path={hls}; HttpOnly"})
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
