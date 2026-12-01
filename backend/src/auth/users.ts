import bcrypt from "bcryptjs";
import type { AppUser } from "@prisma/client";
import { prisma } from "../db/client.js";
import { config } from "../config.js";
import { log } from "../logger.js";
import {
  authenticateJellyfinUser,
  ensureJellyfinUser,
  getJellyfinAuthStatus,
  hasJellyfinSession,
  jellyfinUsernameById,
  invalidateJellyfinToken,
  setJellyfinPassword,
  type JellyfinAuthStatus,
} from "../integrations/jellyfinUsers.js";

export type UserRole = "admin" | "media";
export type UserApprovalStatus = "pending" | "approved";

export interface PublicUser {
  id: string;
  username: string;
  displayName: string | null;
  role: UserRole;
  approvalStatus: UserApprovalStatus;
  jellyfinUserId: string | null;
  jellyfinAuthStatus: JellyfinAuthStatus;
  downloadLimitTotal: number | null;
  downloadLimitDaily: number | null;
  downloadLimitWeekly: number | null;
  active: boolean;
  createdAt: Date;
  updatedAt: Date;
}

const ROLES = new Set<UserRole>(["admin", "media"]);
const APPROVAL_STATUSES = new Set<UserApprovalStatus>(["pending", "approved"]);

interface UserUpdateInput {
  displayName?: string | null;
  role?: UserRole;
  active?: boolean;
  password?: string;
  jellyfinPassword?: string;
  jellyfinUserId?: string | null;
}

const pendingUserUpdates = new Map<string, Promise<PublicUser>>();

export function isUserRole(value: unknown): value is UserRole {
  return typeof value === "string" && ROLES.has(value as UserRole);
}

function isApprovalStatus(value: unknown): value is UserApprovalStatus {
  return typeof value === "string" && APPROVAL_STATUSES.has(value as UserApprovalStatus);
}

export function toPublicUser(user: AppUser): PublicUser {
  return {
    id: user.id,
    username: user.username,
    displayName: user.displayName,
    role: isUserRole(user.role) ? user.role : "media",
    approvalStatus: isApprovalStatus(user.approvalStatus) ? user.approvalStatus : "approved",
    jellyfinUserId: user.jellyfinUserId,
    jellyfinAuthStatus: getJellyfinAuthStatus(user.jellyfinUserId, Boolean(user.jellyfinAccessToken)),
    downloadLimitTotal: user.downloadLimitTotal,
    downloadLimitDaily: user.downloadLimitDaily,
    downloadLimitWeekly: user.downloadLimitWeekly,
    active: user.active,
    createdAt: user.createdAt,
    updatedAt: user.updatedAt,
  };
}

export async function hasUsers(): Promise<boolean> {
  return (await prisma.appUser.count()) > 0;
}

export async function verifyUserCredentials(username: string, password: string) {
  const user = await prisma.appUser.findUnique({ where: { username } });
  if (!user) return null;

  const ok = await bcrypt.compare(password, user.passwordHash);
  return ok ? user : null;
}

export async function getActiveUser(id: string) {
  return prisma.appUser.findFirst({
    where: { id, active: true, approvalStatus: "approved" },
  });
}

export async function listUsers(): Promise<PublicUser[]> {
  const users = await prisma.appUser.findMany({
    orderBy: [{ approvalStatus: "desc" }, { role: "asc" }, { username: "asc" }],
  });
  return users.map(toPublicUser);
}

export async function createFirstAdmin(input: {
  username: string;
  password: string;
  displayName?: string | null;
}): Promise<PublicUser> {
  if (await hasUsers()) throw new Error("setup already completed");
  return createUser({
    username: input.username,
    password: input.password,
    displayName: input.displayName?.trim() || "Admin",
    role: "admin",
  });
}

export async function createUser(input: {
  username: string;
  password: string;
  displayName?: string | null;
  role: UserRole;
}): Promise<PublicUser> {
  const username = input.username.trim();
  if (!username) throw new Error("username required");
  if (input.password.length < 6) throw new Error("password must be at least 6 chars");
  if (await prisma.appUser.findUnique({ where: { username }, select: { id: true } })) {
    throw new Error("username already exists");
  }
  const user = await prisma.appUser.create({
    data: {
      username,
      displayName: input.displayName?.trim() || null,
      passwordHash: await bcrypt.hash(input.password, 10),
      role: input.role,
      approvalStatus: "approved",
      active: true,
    },
  });
  await refreshUserJellyfinTokenOnLogin(user, input.password);
  return toPublicUser(await prisma.appUser.findUniqueOrThrow({ where: { id: user.id } }));
}

export async function createPendingUser(input: {
  username: string;
  password: string;
  displayName?: string | null;
}): Promise<PublicUser> {
  const username = input.username.trim();
  if (!username) throw new Error("username required");
  if (input.password.length < 6) throw new Error("password must be at least 6 chars");
  if (await prisma.appUser.findUnique({ where: { username }, select: { id: true } })) {
    throw new Error("username already exists");
  }

  const user = await prisma.appUser.create({
    data: {
      username,
      displayName: input.displayName?.trim() || null,
      passwordHash: await bcrypt.hash(input.password, 10),
      role: "media",
      approvalStatus: "pending",
      active: true,
    },
  });
  return toPublicUser(user);
}

export async function approveUser(id: string, role: UserRole): Promise<PublicUser> {
  const current = await prisma.appUser.findUnique({ where: { id } });
  if (!current) throw new Error("user not found");
  if (current.approvalStatus !== "pending") throw new Error("user is not pending approval");

  const user = await prisma.appUser.update({
    where: { id },
    data: {
      role,
      approvalStatus: "approved",
      active: true,
    },
  });
  if (config.media.jellyfin.configured) {
    // The registration stores a bcrypt hash. Provision on the first approved login.
    log.info("jellyfin-auth", `Jellyfin sync scheduled for the next sign-in of approved Pultra user ${id}`);
  }
  return toPublicUser(user);
}

export async function updateUser(id: string, input: UserUpdateInput): Promise<PublicUser> {
  // Keep both Jellyfin password requests and the local commit together when admins save concurrently.
  const previous = pendingUserUpdates.get(id) ?? Promise.resolve();
  const apply = () => applyUserUpdate(id, input);
  const update = previous.then(apply, apply);
  pendingUserUpdates.set(id, update);
  try {
    return await update;
  } finally {
    if (pendingUserUpdates.get(id) === update) pendingUserUpdates.delete(id);
  }
}

async function applyUserUpdate(id: string, input: UserUpdateInput): Promise<PublicUser> {
  const current = await prisma.appUser.findUnique({ where: { id } });
  if (!current) throw new Error("user not found");

  const nextRole = input.role ?? (current.role as UserRole);
  const nextActive = input.active ?? current.active;
  await assertKeepsActiveAdmin(current.id, nextRole, nextActive);

  const passwordHash = input.password ? await bcrypt.hash(assertPassword(input.password), 10) : undefined;
  const jellyfinUserId = input.jellyfinUserId === undefined ? current.jellyfinUserId : input.jellyfinUserId || null;
  const changedLink = jellyfinUserId !== current.jellyfinUserId;
  let nextJellyfinAccessToken: string | null | undefined;
  if (changedLink) nextJellyfinAccessToken = null;

  if (input.jellyfinPassword !== undefined && (!jellyfinUserId || input.password || !config.media.jellyfin.configured)) {
    throw new Error("Для входа в Jellyfin выберите профиль и введите его текущий пароль отдельно");
  }
  if (jellyfinUserId && config.media.jellyfin.configured && (changedLink || input.password || input.jellyfinPassword !== undefined)) {
    try {
      const username = await jellyfinUsernameById(jellyfinUserId);
      if (!username) throw new Error("Профиль Jellyfin не найден");
      if (input.password) {
        await setJellyfinPassword(jellyfinUserId, input.password);
        // Jellyfin revokes the user's other sessions when it installs the new password.
        if (!changedLink && current.jellyfinAccessToken) {
          await invalidateJellyfinToken(id, current.jellyfinAccessToken);
        }
        nextJellyfinAccessToken = null;
        const auth = await authenticateLinkedUser(id, jellyfinUserId, username, input.password).catch(() => null);
        if (auth) nextJellyfinAccessToken = auth.accessToken;
        else log.warn("jellyfin-auth", `Password synced but Jellyfin sign-in failed for Pultra user ${id}`);
      } else if (input.jellyfinPassword !== undefined) {
        const auth = await authenticateLinkedUser(id, jellyfinUserId, username, input.jellyfinPassword);
        if (!auth) throw new Error("Jellyfin не принял пароль выбранного профиля");
        nextJellyfinAccessToken = auth.accessToken;
      }
    } catch (error) {
      log.warn("jellyfin-auth", `Jellyfin settings sync failed for Pultra user ${id}`);
      throw error;
    }
  }

  const user = await prisma.appUser.update({
    where: { id },
    data: {
      ...(input.displayName !== undefined
        ? { displayName: input.displayName?.trim() || null }
        : {}),
      ...(input.role ? { role: input.role } : {}),
      ...(input.active !== undefined ? { active: input.active } : {}),
      ...(changedLink ? { jellyfinUserId } : {}),
      ...(nextJellyfinAccessToken !== undefined ? { jellyfinAccessToken: nextJellyfinAccessToken } : {}),
      ...(passwordHash ? { passwordHash } : {}),
    },
  });
  if (changedLink || nextJellyfinAccessToken) {
    log.info("jellyfin-auth", `Jellyfin status for Pultra user ${id} is ${toPublicUser(user).jellyfinAuthStatus}`);
  }
  return toPublicUser(user);
}

async function authenticateLinkedUser(appUserId: string, jellyfinUserId: string, username: string, password: string) {
  const auth = await authenticateJellyfinUser({ appUserId, username, password });
  return auth?.userId === jellyfinUserId ? auth : null;
}

export async function refreshUserJellyfinTokenOnLogin(user: AppUser, password: string): Promise<void> {
  if (!config.media.jellyfin.configured) return;
  try {
    // The user may have linked a Jellyfin account with a different password.
    if (user.jellyfinUserId && user.jellyfinAccessToken
      && await hasJellyfinSession(user.id, user.jellyfinUserId, user.jellyfinAccessToken)) return;
    const jellyfinUser = user.jellyfinUserId
      ? { id: user.jellyfinUserId, name: await jellyfinUsernameById(user.jellyfinUserId) }
      : await ensureJellyfinUser({ username: user.username, password });
    const auth = jellyfinUser?.name
      ? await authenticateLinkedUser(user.id, jellyfinUser.id, jellyfinUser.name, password)
      : null;
    if (!auth) {
      log.warn("jellyfin-auth", `Jellyfin profile not found or credentials rejected for Pultra user ${user.id}`);
      return;
    }
    await prisma.appUser.updateMany({
      where: { id: user.id, jellyfinUserId: user.jellyfinUserId, passwordHash: user.passwordHash, active: true },
      data: { jellyfinUserId: auth.userId, jellyfinAccessToken: auth.accessToken },
    });
  } catch {
    log.warn("jellyfin-auth", `Could not refresh the Jellyfin session for Pultra user ${user.id}`);
  }
}

export async function deleteUser(id: string): Promise<void> {
  const current = await prisma.appUser.findUnique({ where: { id } });
  if (!current) throw new Error("user not found");
  await assertKeepsActiveAdmin(current.id, "media", false);
  await prisma.appUser.delete({ where: { id } });
}

function assertPassword(password: string): string {
  if (password.length < 6) throw new Error("password must be at least 6 chars");
  return password;
}

async function assertKeepsActiveAdmin(
  changedUserId: string,
  nextRole: UserRole,
  nextActive: boolean,
): Promise<void> {
  const admins = await prisma.appUser.findMany({
    where: { role: "admin", active: true },
    select: { id: true },
  });
  const activeAdminIds = new Set(admins.map((user) => user.id));
  if (nextRole === "admin" && nextActive) activeAdminIds.add(changedUserId);
  else activeAdminIds.delete(changedUserId);

  if (activeAdminIds.size === 0) {
    throw new Error("at least one active admin is required");
  }
}
