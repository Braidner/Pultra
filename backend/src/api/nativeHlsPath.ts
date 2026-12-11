import { videoProxyItem } from "../integrations/media.js";

export const PROXY_PREFIX = "/api/media/jellyfin/";

// Jellyfin serializes catalog IDs as N-format GUIDs and can return the same GUID
// in D format in PlaybackInfo, variant playlists and subtitle URIs.
export function hlsItemId(value: unknown): string | undefined {
  if (typeof value !== "string" ||
      !/^(?:[a-f\d]{32}|[a-f\d]{8}(?:-[a-f\d]{4}){3}-[a-f\d]{12})$/i.test(value)) return;
  return value.replaceAll("-", "").toLowerCase();
}

export function hlsResourceId(path: string): string | undefined {
  if (!/\.(?:m3u8|ts|mp4|m4s|vtt|aac|mp3|jpg|jpeg|webp)$/i.test(path)) return;
  return hlsItemId(videoProxyItem(path));
}

export function removeUpstreamCredentials(url: URL) {
  for (const name of [...url.searchParams.keys()]) {
    if (/^(api_key|apikey|x-emby-token|access_token)$/i.test(name)) url.searchParams.delete(name);
  }
}

export function publicManifest(playbackUrl: string, requestedId: string) {
  if (!playbackUrl.startsWith(PROXY_PREFIX)) return;
  const url = new URL(playbackUrl, "http://localhost");
  if (!url.pathname.startsWith(PROXY_PREFIX) || !/\.m3u8$/i.test(url.pathname)) return;
  const resource = url.pathname.slice(PROXY_PREFIX.length);
  const id = hlsItemId(requestedId);
  if (!id || hlsResourceId(resource) !== id) return;
  removeUpstreamCredentials(url);
  const [videos, , ...file] = resource.split("/");
  const directory = `${videos}/${requestedId}/`;
  return { id, directory, resource: directory + file.join("/") + url.search };
}
