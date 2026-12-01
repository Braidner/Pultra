import assert from "node:assert/strict";
import test from "node:test";
import {
  createJellyfinDownloadTicket,
  resolveJellyfinDownloadTicket,
} from "../src/api/jellyfinDownload.js";

test("Jellyfin download ticket retains its item and requester until expiry", () => {
  const now = Date.parse("2026-07-25T12:00:00.000Z");
  const itemId = "0123456789abcdef0123456789abcdef";
  const user = { appUserId: "viewer" };
  const ticket = createJellyfinDownloadTicket(itemId, user, now);

  assert.match(ticket, /^[a-f0-9]{48}$/);
  assert.deepEqual(resolveJellyfinDownloadTicket(ticket, now + 1_000), {
    itemId, user, expiresAt: now + 15 * 60_000,
  });
  assert.equal(resolveJellyfinDownloadTicket(ticket, now + 16 * 60_000), undefined);
});

test("Jellyfin download ticket rejects unsafe item ids", () => {
  assert.throws(() => createJellyfinDownloadTicket("../../etc/passwd", { appUserId: "viewer" }), /invalid Jellyfin item id/);
});

test("video proxy cannot be used to reach the audio library or other service-key routes", async () => {
  const { videoProxyItem } = await import("../src/integrations/media.js");
  const id="b".repeat(32);
  assert.equal(videoProxyItem("videos/"+id+"/hls1/main/4.ts"),id);
  assert.equal(videoProxyItem("Videos/"+id+"/Trickplay/320/tiles.m3u8"),id);
  for(const path of ["Audio/"+id+"/stream","Items/"+id+"/Download","Videos/"+id+"/../../Audio/"+id+"/stream","Videos/"+id+"/%2e%2e/Items","Users"]) assert.equal(videoProxyItem(path),null);
});
