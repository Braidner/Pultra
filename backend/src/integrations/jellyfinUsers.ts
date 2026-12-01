import { config } from "../config.js";
import { prisma } from "../db/client.js";
import { log } from "../logger.js";

export interface JellyfinUserRef {
  id: string;
  name: string;
}

export interface JellyfinAuthResult {
  userId: string;
  username: string;
  accessToken: string;
}

export type JellyfinAuthStatus = "not_linked" | "token_ok" | "needs_auth";

export function getJellyfinAuthStatus(userId: string | null, hasToken: boolean): JellyfinAuthStatus {
  if (!userId) return "not_linked";
  return hasToken ? "token_ok" : "needs_auth";
}

interface JfUserDto {
  Id: string;
  Name: string;
  Policy?: Record<string, unknown>;
}

export function jellyfinServiceHeaders(): Record<string, string> {
  return { Authorization: `MediaBrowser Token="${config.media.jellyfin.apiKey!}"` };
}

export function jellyfinClientAuthHeader(token: string, deviceId: string): string {
  const client = `MediaBrowser Client="Pultra", Device="Pultra", DeviceId="${deviceId}", Version="0.1.0"`;
  return token ? `${client}, Token="${token}"` : client;
}

export function jellyfinUserHeaders(token: string, appUserId: string): Record<string, string> {
  return { Authorization: jellyfinClientAuthHeader(token, `pultra-${appUserId}`) };
}

export class JellyfinAuthRequired extends Error {
  readonly reason = "jellyfin_auth_required";

  constructor() {
    super("Войдите в Pultra повторно, чтобы восстановить доступ к Jellyfin");
  }
}

export async function invalidateJellyfinToken(appUserId: string, token: string): Promise<boolean> {
  // A delayed 401 must not clear a token obtained by a newer sign-in.
  const { count } = await prisma.appUser.updateMany({
    where: { id: appUserId, jellyfinAccessToken: token },
    data: { jellyfinAccessToken: null },
  });
  return count > 0;
}

export async function checkJellyfinUserResponse(res: Response, appUserId: string, token: string): Promise<void> {
  if (res.status !== 401) return;
  await res.body?.cancel();
  if (await invalidateJellyfinToken(appUserId, token)) {
    log.warn("jellyfin-auth", `Jellyfin rejected the saved session for Pultra user ${appUserId}`);
  }
  throw new JellyfinAuthRequired();
}

function assertConfigured(): void {
  if (!config.media.jellyfin.configured) throw new Error("Jellyfin не настроен");
}

function sameUsername(a: string, b: string): boolean {
  return a.trim().toLocaleLowerCase() === b.trim().toLocaleLowerCase();
}

async function jfFetch(path: string, init: RequestInit = {}): Promise<Response> {
  assertConfigured();
  return fetch(`${config.media.jellyfin.url}${path}`, {
    ...init,
    headers: {
      ...jellyfinServiceHeaders(),
      ...(init.headers ?? {}),
    },
    redirect: "error",
    signal: init.signal ?? AbortSignal.timeout(8_000),
  });
}

async function jellyfinSessionUser(appUserId: string, token: string): Promise<JfUserDto | null> {
  const res = await jfFetch("/Users/Me", { headers: jellyfinUserHeaders(token, appUserId) });
  if (res.ok) return await res.json() as JfUserDto;
  await res.body?.cancel();
  if (res.status === 401) await invalidateJellyfinToken(appUserId, token);
  log.warn("jellyfin-auth", `Jellyfin session check returned HTTP ${res.status} for Pultra user ${appUserId}`);
  if (res.status === 401 || res.status === 403) return null;
  throw new Error(`Jellyfin /Users/Me responded ${res.status}`);
}

export async function hasJellyfinSession(appUserId: string, jellyfinUserId: string, token: string): Promise<boolean> {
  return (await jellyfinSessionUser(appUserId, token))?.Id === jellyfinUserId;
}

export async function listJellyfinUsers(): Promise<JellyfinUserRef[]> {
  if (!config.media.jellyfin.configured) return [];
  const res = await jfFetch("/Users");
  if (!res.ok) throw new Error(`Jellyfin /Users responded ${res.status}`);
  const users = (await res.json()) as JfUserDto[];
  return users.map((user) => ({ id: user.Id, name: user.Name }));
}

export async function jellyfinUsernameById(jellyfinUserId: string): Promise<string | null> {
  if (!config.media.jellyfin.configured) return null;
  const users = await listJellyfinUsers();
  return users.find((user) => user.id === jellyfinUserId)?.name ?? null;
}

export async function authenticateJellyfinUser(input: {
  appUserId: string;
  username: string;
  password: string;
}): Promise<JellyfinAuthResult | null> {
  if (!config.media.jellyfin.configured) return null;
  const res = await fetch(`${config.media.jellyfin.url}/Users/AuthenticateByName`, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      ...jellyfinUserHeaders("", input.appUserId),
    },
    body: JSON.stringify({ Username: input.username, Pw: input.password }),
    signal: AbortSignal.timeout(8_000),
    redirect: "error",
  });
  if (!res.ok) {
    await res.body?.cancel();
    if (res.status === 401 || res.status === 403) return null;
    throw new Error(`Jellyfin AuthenticateByName responded ${res.status}`);
  }
  const body = (await res.json()) as {
    User?: { Id?: string; Name?: string };
    AccessToken?: string;
  };
  const userId = body.User?.Id;
  const username = body.User?.Name;
  const accessToken = body.AccessToken;
  if (!userId || !username || !accessToken) return null;
  return { userId, username, accessToken };
}

export async function setDefaultJellyfinPolicy(jellyfinUserId: string): Promise<void> {
  if (!config.media.jellyfin.configured) return;
  const current = await jfFetch(`/Users/${encodeURIComponent(jellyfinUserId)}`);
  if (!current.ok) throw new Error(`Jellyfin user lookup responded ${current.status}`);
  const user = (await current.json()) as JfUserDto;
  const policy = {
    ...(user.Policy ?? {}),
    IsAdministrator: false,
    IsDisabled: false,
    EnableAllFolders: true,
    EnableMediaPlayback: true,
    EnableLiveTvAccess: false,
  };
  const res = await jfFetch(`/Users/${encodeURIComponent(jellyfinUserId)}/Policy`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(policy),
  });
  if (!res.ok && res.status !== 204) {
    throw new Error(`Jellyfin policy update responded ${res.status}`);
  }
}

export async function setJellyfinPassword(jellyfinUserId: string, password: string): Promise<void> {
  assertConfigured();
  const adminHeaders = await jellyfinAdminHeaders(jellyfinUserId);
  const path = `/Users/${encodeURIComponent(jellyfinUserId)}/Password`;

  const postPassword = (headers: Record<string, string>, body: object) => jfFetch(path, {
    method: "POST",
    headers: { ...headers, "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });

  let headers = adminHeaders ?? jellyfinServiceHeaders();
  let reset = await postPassword(headers, { ResetPassword: true });
  if (adminHeaders && (reset.status === 401 || reset.status === 403)) {
    await reset.body?.cancel();
    headers = jellyfinServiceHeaders();
    reset = await postPassword(headers, { ResetPassword: true });
  }
  if (!reset.ok) {
    await reset.body?.cancel();
    throw new Error(`Jellyfin отклонил сброс пароля (HTTP ${reset.status}). Войдите под администратором Jellyfin в Pultra или смените пароль в интерфейсе Jellyfin.`);
  }
  await reset.body?.cancel();

  // Keep the same credential for both steps. A retry starts over with a reset.
  let updated: Response;
  try {
    updated = await postPassword(headers, { CurrentPw: "", NewPw: password });
  } catch {
    throw new Error("Jellyfin сбросил пароль, но не подтвердил установку нового. Повторите синхронизацию или установите пароль через Jellyfin.");
  }
  await updated.body?.cancel();
  if (!updated.ok) {
    throw new Error(`Jellyfin сбросил пароль, но отклонил установку нового (HTTP ${updated.status}). Повторите синхронизацию или установите пароль через Jellyfin.`);
  }
}

async function jellyfinAdminHeaders(targetUserId: string): Promise<Record<string, string> | null> {
  const candidates = await prisma.appUser.findMany({
    where: { role: "admin", approvalStatus: "approved", active: true, jellyfinAccessToken: { not: null } },
    select: { id: true, jellyfinUserId: true, jellyfinAccessToken: true },
  });
  // Prefer a separate administrator. Jellyfin may check CurrentPw for self-service.
  candidates.sort((a, b) => Number(a.jellyfinUserId === targetUserId) - Number(b.jellyfinUserId === targetUserId));
  for (const candidate of candidates) {
    if (!candidate.jellyfinAccessToken || !candidate.jellyfinUserId) continue;
    try {
      const user = await jellyfinSessionUser(candidate.id, candidate.jellyfinAccessToken);
      if (user?.Id === candidate.jellyfinUserId && user.Policy?.IsAdministrator === true) {
        return jellyfinUserHeaders(candidate.jellyfinAccessToken, candidate.id);
      }
    } catch {
      log.warn("jellyfin-auth", `Could not verify the Jellyfin admin session for Pultra user ${candidate.id}`);
    }
  }
  return null;
}

export async function ensureJellyfinUser(input: {
  username: string;
  password: string;
}): Promise<JellyfinUserRef | null> {
  if (!config.media.jellyfin.configured) return null;
  const users = await listJellyfinUsers();
  const existing = users.find((user) => sameUsername(user.name, input.username));
  if (existing) return existing;

  const res = await jfFetch("/Users/New", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ Name: input.username, Password: input.password }),
  });
  if (!res.ok) throw new Error(`Jellyfin user create responded ${res.status}`);
  const created = (await res.json()) as JfUserDto;
  await setDefaultJellyfinPolicy(created.Id);
  return { id: created.Id, name: created.Name };
}
