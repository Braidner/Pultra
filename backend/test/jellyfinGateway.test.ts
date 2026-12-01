import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { once } from "node:events";
import { createServer, request, type Server } from "node:http";
import { type AddressInfo } from "node:net";
import { type Duplex } from "node:stream";
import { setTimeout as delay } from "node:timers/promises";
import { after, before, test } from "node:test";
import cors from "cors";
import express from "express";
import { request as undiciRequest } from "undici";

let target: Server;
let proxy: Server;
let origin: string;
let upstream: string;
let upgradeUrl: string | undefined;
let upgradeAuth: string | undefined;
let onClientDisconnect: (() => void) | undefined;
const activeTunnels = new Set<Duplex>();

async function listen(server: Server) {
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  return `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
}

before(async () => {
  target = createServer(async (req, res) => {
    const url = new URL(req.url!, "http://jellyfin.test");
    if (url.pathname.endsWith("/cors")) {
      res.setHeader("Access-Control-Allow-Origin", "https://client.test");
      res.setHeader("Access-Control-Allow-Methods", "GET");
      return res.writeHead(req.method === "OPTIONS" ? 204 : 200).end();
    }
    if (url.pathname.endsWith("/redirect")) {
      const locations = {
        absolute: `${upstream}/jellyfin/web/index.html?from=%2f#home`,
        root: "/jellyfin/web/index.html?from=%2f#home",
        relative: "web/index.html?from=%2f#home",
        forwarded: "https://pultra.test:4443/web/index.html?from=%2f#home",
        prefixed: "https://pultra.test:4443/jf/web/index.html?from=%2f#home",
        external: "https://login.example.test/",
      };
      const choice = url.searchParams.get("type") as keyof typeof locations;
      return res.writeHead(302, { Location: locations[choice] }).end();
    }
    if (url.pathname.endsWith("/cookies")) {
      res.setHeader("Set-Cookie", ["first=value; Expires=Wed, 21 Oct 2015 07:28:00 GMT", "second=value"]);
      res.setHeader("Link", ["</one>; rel=preload", "</two>; rel=preload"]);
      return res.end();
    }
    if (url.pathname.endsWith("/System/Info/Public")) {
      res.setHeader("Content-Type", "Application/JSON; charset=utf-8");
      return res.end(JSON.stringify({ LocalAddress: "http://172.20.0.4:8096", ServerName: "Jellyfin", Other: `${upstream}/jellyfin/items` }));
    }
    if (url.pathname.endsWith("/stream")) {
      res.setHeader("Content-Type", "video/mp4");
      res.setHeader("Content-Length", "6");
      res.write("abc");
      await delay(1_250);
      return res.end("def");
    }
    if (url.pathname.endsWith("/slow-headers")) {
      await delay(1_250);
      return res.end("too late");
    }
    if (url.pathname.endsWith("/cancel")) {
      res.on("close", () => onClientDisconnect?.());
      res.setHeader("Content-Type", "video/mp4");
      return res.write("stream started");
    }
    const chunks: Buffer[] = [];
    for await (const chunk of req) chunks.push(chunk);
    res.setHeader("Content-Type", "application/json");
    res.end(JSON.stringify({
      body: Buffer.concat(chunks).toString("base64"),
      url: req.url,
      type: req.headers["content-type"],
      authorization: req.headers.authorization,
    }));
  });
  target.on("upgrade", (req, socket, head) => {
    activeTunnels.add(socket);
    socket.once("close", () => activeTunnels.delete(socket));
    upgradeUrl = req.url;
    upgradeAuth = req.headers.authorization;
    const accept = createHash("sha1").update(req.headers["sec-websocket-key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest("base64");
    socket.write(
      "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" +
      `Sec-WebSocket-Accept: ${accept}\r\n\r\n`,
    );
    socket.write(Buffer.from([0x81, 0x02, 0x68, 0x69]));
    // Echo bytes with a server-side frame so the test can check both directions.
    const echo = (data: Buffer) => {
      const payload = data.subarray(6).map((byte, index) => byte ^ data[2 + (index % 4)]);
      socket.write(Buffer.concat([Buffer.from([0x81, payload.length]), payload]));
    };
    if (head.length) echo(head);
    socket.on("data", echo);
  });
  upstream = await listen(target);
  process.env.ENV_FILE_PATH = "/nonexistent/pultra-gateway-test.env";
  process.env.JELLYFIN_URL = upstream + "/jellyfin///";
  delete process.env.JELLYFIN_API_KEY;
  const { attachJellyfinGatewayUpgrade, createJellyfinGatewayRouter } = await import("../src/api/jellyfinGateway.js");
  const app = express();
  app.use("/jf", createJellyfinGatewayRouter(1_000));
  app.use(cors());
  app.use(express.json());
  proxy = createServer(app);
  attachJellyfinGatewayUpgrade(proxy);
  origin = await listen(proxy);
});

after(async () => {
  for (const socket of activeTunnels) socket.destroy();
  for (const server of [proxy, target]) {
    if (!server) continue;
    server.closeAllConnections();
    await new Promise<void>((resolve) => server.close(() => resolve()));
  }
});

test("Jellyfin supplies CORS headers for preflights and cross-origin requests", async () => {
  for (const method of ["OPTIONS", "GET"]) {
    const res = await fetch(origin + "/jf/cors", {
      method,
      headers: { Origin: "https://client.test", "Access-Control-Request-Method": "GET" },
    });
    assert.equal(res.status, method === "OPTIONS" ? 204 : 200);
    assert.equal(res.headers.get("access-control-allow-origin"), "https://client.test");
    assert.equal(res.headers.get("access-control-allow-methods"), "GET");
  }
});

test("forwards JSON bytes, auth and the original query without reserializing", async () => {
  const body = '{  "one": true, "other": "тест" }\n';
  const suffix = "/PlaybackInfo?q=a%20b&x=%2f&x=%2F&flag&plus=a+b&q=last";
  const res = await fetch(origin + "/jf" + suffix, {
    method: "POST",
    headers: { "Content-Type": "Application/Json; Charset=UTF-8", Authorization: "MediaBrowser test" },
    body,
  });
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), {
    url: "/jellyfin" + suffix, body: Buffer.from(body).toString("base64"),
    type: "Application/Json; Charset=UTF-8", authorization: "MediaBrowser test",
  });
});

test("forwards large chunked requests even with the app's JSON middleware enabled", async () => {
  const body = JSON.stringify({ profile: "a".repeat(180_000) });
  const data = await new Promise<string>((resolve, reject) => {
    const req = request(origin + "/jf/Sessions/Capabilities/Full", {
      method: "POST", headers: { "Content-Type": "application/vnd.jellyfin+json" },
    }, async (res) => {
      try {
        assert.equal(res.statusCode, 200);
        const chunks: Buffer[] = [];
        for await (const chunk of res) chunks.push(chunk);
        resolve(JSON.parse(Buffer.concat(chunks).toString()).body);
      } catch (error) {
        reject(error);
      }
    });
    req.on("error", reject);
    req.write(body.slice(0, 80_000));
    req.end(body.slice(80_000));
  });
  assert.equal(Buffer.from(data, "base64").toString(), body);
});

test("keeps empty Quick Connect and logout posts empty", async () => {
  for (const endpoint of ["/QuickConnect/Initiate", "/Sessions/Logout"]) {
    const res = await fetch(origin + "/jf" + endpoint, {
      method: "POST", headers: { "Content-Type": "application/json" },
    });
    assert.equal(res.status, 200);
    assert.deepEqual(await res.json(), { url: "/jellyfin" + endpoint, body: "", type: "application/json" });
  }
});

test("does not follow upstream redirects and rewrites same-server Location URLs", async () => {
  for (const type of ["absolute", "root", "relative", "forwarded", "prefixed", "external"]) {
    const res = await undiciRequest(origin + "/jf/redirect?type=" + type, {
      headers: { Host: "pultra.test:4443", "X-Forwarded-Proto": "https" },
    });
    await res.body.dump();
    assert.equal(res.statusCode, 302);
    assert.equal(res.headers.location, type === "external"
      ? "https://login.example.test/"
      : "https://pultra.test:4443/jf/web/index.html?from=%2f#home");
  }
});

test("forwards repeated cookies and list-valued headers", async () => {
  const res = await fetch(origin + "/jf/cookies");
  assert.deepEqual(res.headers.getSetCookie(), ["first=value; Expires=Wed, 21 Oct 2015 07:28:00 GMT", "second=value"]);
  assert.equal(res.headers.get("link"), "</one>; rel=preload, </two>; rel=preload");
});

test("rewrites the advertised address with the external protocol, port and mount path", async () => {
  const res = await undiciRequest(origin + "/jf/System/Info/Public", {
    headers: { Host: "pultra.test:3000", "X-Forwarded-Proto": "https, http" },
  });
  assert.equal(res.statusCode, 200);
  assert.deepEqual(await res.body.json(), {
    LocalAddress: "https://pultra.test:3000/jf",
    ServerName: "Jellyfin",
    Other: "https://pultra.test:3000/jf/items",
  });
});

test("the header timeout rejects a stalled handshake but lets an open response keep streaming", async () => {
  const [stream, late] = await Promise.all([
    fetch(origin + "/jf/stream"),
    fetch(origin + "/jf/slow-headers"),
  ]);
  assert.equal(stream.headers.get("content-length"), "6");
  assert.equal(await stream.text(), "abcdef");
  assert.equal(late.status, 502);
  await late.body?.cancel();
});

test("disconnecting a streaming client closes the upstream", { timeout: 3_000 }, async () => {
  const closed = new Promise<void>((resolve) => { onClientDisconnect = resolve; });
  const abort = new AbortController();
  const res = await fetch(origin + "/jf/cancel", { signal: abort.signal });
  assert.equal(res.status, 200);
  abort.abort();
  await closed;
  onClientDisconnect = undefined;
});

test("proxies WebSocket upgrades and frames only on the Jellyfin socket route", { timeout: 3_000 }, async () => {
  const wrongRoute = await new Promise<number | undefined>((resolve, reject) => {
    const req = request(origin + "/jf/not-socket", {
      headers: { Connection: "Upgrade", Upgrade: "websocket" },
    }, (response) => { response.resume(); resolve(response.statusCode); });
    req.on("error", reject);
    req.end();
  });
  assert.equal(wrongRoute, 404);

  const key = "dGhlIHNhbXBsZSBub25jZQ==";
  const [res, socket, head] = await new Promise<[import("node:http").IncomingMessage, Duplex, Buffer]>((resolve, reject) => {
    const req = request(origin + "/jf/socket?api_key=a%2Fb&deviceId=device", {
      headers: {
        Connection: "Upgrade", Upgrade: "websocket", "Sec-WebSocket-Key": key, "Sec-WebSocket-Version": "13",
        Authorization: "MediaBrowser client",
      },
    });
    req.once("error", reject);
    req.once("upgrade", (...args) => resolve(args));
    req.once("response", (response) => reject(new Error(`Expected upgrade, got ${response.statusCode}`)));
    req.end();
  });
  try {
    assert.equal(res.statusCode, 101);
    assert.equal(res.headers["sec-websocket-accept"], "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=");
    assert.equal(upgradeUrl, "/jellyfin/socket?api_key=a%2Fb&deviceId=device");
    assert.equal(upgradeAuth, "MediaBrowser client");
    assert.deepEqual(head.length ? head : (await once(socket, "data"))[0], Buffer.from([0x81, 2, 0x68, 0x69]));
    const reply = once(socket, "data");
    socket.write(Buffer.from([0x81, 0x82, 1, 2, 3, 4, 0x6f ^ 1, 0x6b ^ 2]));
    assert.deepEqual((await reply)[0], Buffer.from([0x81, 2, 0x6f, 0x6b]));
  } finally {
    socket.destroy();
  }
});
