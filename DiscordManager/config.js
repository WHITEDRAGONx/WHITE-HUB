export const CONFIG = {
  token: process.env.DISCORD_BOT_TOKEN,
  guildId: process.env.DISCORD_GUILD_ID,
  ownerId: process.env.DISCORD_OWNER_ID,
  prefix: process.env.COMMAND_PREFIX || "+",
  moderatorRoleId: process.env.MODERATOR_ROLE_ID || "",
  allowedInviteCodes: new Set((process.env.ALLOWED_INVITE_CODES || "c89KmYuTbE").split(",").map((v) => v.trim().toLowerCase()).filter(Boolean)),
  maxMentions: Number(process.env.ANTISPAM_MAX_MENTIONS || 5),
  floodCount: Number(process.env.ANTISPAM_FLOOD_COUNT || 7),
  floodWindowMs: Number(process.env.ANTISPAM_FLOOD_WINDOW_MS || 5000),
  repeatCount: Number(process.env.ANTISPAM_REPEAT_COUNT || 4),
  repeatWindowMs: Number(process.env.ANTISPAM_REPEAT_WINDOW_MS || 10000),
};

const required = ["DISCORD_BOT_TOKEN", "DISCORD_GUILD_ID", "DISCORD_OWNER_ID"];
const missing = required.filter((key) => !process.env[key]);
if (missing.length) throw new Error("Missing environment variables: " + missing.join(", "));

export function isOwner(userId) {
  return userId === CONFIG.ownerId;
}

export function isModerator(member) {
  if (!member) return false;
  if (isOwner(member.id)) return true;
  if (CONFIG.moderatorRoleId && member.roles.cache.has(CONFIG.moderatorRoleId)) return true;
  return member.roles.cache.some((role) => ["WHITE HUB Moderator", "WHITE HUB Staff"].includes(role.name));
}

export function isTrusted(member) {
  return Boolean(member && (isOwner(member.id) || member.permissions.has("Administrator") || isModerator(member)));
}

export function cleanReason(value, fallback = "No reason provided.") {
  return String(value || fallback).trim().slice(0, 450) || fallback;
}

export function parseUserId(value) {
  return String(value || "").replace(/[<@!>]/g, "");
}

export function parseDuration(value) {
  const match = /^(\d+)(s|m|h|d)$/i.exec(String(value || ""));
  if (!match) return null;
  const factor = { s: 1000, m: 60000, h: 3600000, d: 86400000 }[match[2].toLowerCase()];
  const ms = Number(match[1]) * factor;
  return Number.isFinite(ms) && ms >= 5000 && ms <= 28 * 86400000 ? ms : null;
}

export function formatDuration(ms) {
  if (ms % 86400000 === 0) return String(ms / 86400000) + "d";
  if (ms % 3600000 === 0) return String(ms / 3600000) + "h";
  if (ms % 60000 === 0) return String(ms / 60000) + "m";
  return String(Math.round(ms / 1000)) + "s";
}
