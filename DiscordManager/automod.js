import { CONFIG, isTrusted, formatDuration } from "./config.js";
import { sendAutoModAlert } from "./logging.js";

const historyByUser = new Map();
const actionCooldown = new Map();

function extractInvite(content) {
  const match = /(?:discord\.gg\/|discord(?:app)?\.com\/invite\/)([a-z0-9-]+)/i.exec(content);
  return match?.[1]?.toLowerCase() || null;
}

async function timeoutForAutoMod(message, reason, durationMs) {
  const key = message.guild.id + ":" + message.author.id;
  const now = Date.now();
  if (now - (actionCooldown.get(key) || 0) < 15000) return;
  actionCooldown.set(key, now);
  try {
    const member = message.member || await message.guild.members.fetch(message.author.id);
    if (!member.moderatable || isTrusted(member)) return;
    await member.timeout(durationMs, "WHITE HUB AutoMod: " + reason);
    await sendAutoModAlert(message.guild, "Automatic moderation action",
      "Member: " + message.author.tag + " (" + message.author.id + ")\nChannel: <#" + message.channel.id + ">\nAction: timeout " + formatDuration(durationMs) + "\nReason: " + reason);
  } catch (error) {
    console.error("AutoMod timeout failed:", error.message);
  }
}

export async function handleAutoMod(message) {
  if (!message.guild || message.guild.id !== CONFIG.guildId || message.author.bot || !message.member || isTrusted(message.member)) return false;

  const now = Date.now();
  const key = message.guild.id + ":" + message.author.id;
  const normalized = message.content.trim().toLowerCase().replace(/\s+/g, " ");
  const history = (historyByUser.get(key) || []).filter((entry) => now - entry.at <= Math.max(CONFIG.floodWindowMs, CONFIG.repeatWindowMs));
  history.push({ at: now, content: normalized });
  historyByUser.set(key, history);

  const invite = extractInvite(message.content);
  if (invite && !CONFIG.allowedInviteCodes.has(invite)) {
    await message.delete().catch(() => {});
    await timeoutForAutoMod(message, "Unapproved Discord invite link", 60000);
    await sendAutoModAlert(message.guild, "Blocked invite link", message.author.tag + " (" + message.author.id + ") posted an unapproved invite in <#" + message.channel.id + ">.");
    return true;
  }

  const mentions = message.mentions.users.size + message.mentions.roles.size;
  if (message.mentions.everyone || mentions > CONFIG.maxMentions) {
    await message.delete().catch(() => {});
    await timeoutForAutoMod(message, "Excessive mentions", 120000);
    return true;
  }

  const flood = history.filter((entry) => now - entry.at <= CONFIG.floodWindowMs).length;
  const repeated = normalized ? history.filter((entry) => entry.content === normalized && now - entry.at <= CONFIG.repeatWindowMs).length : 0;
  if (flood >= CONFIG.floodCount || repeated >= CONFIG.repeatCount) {
    await message.delete().catch(() => {});
    const duration = flood >= CONFIG.floodCount + 3 || repeated >= CONFIG.repeatCount + 2 ? 300000 : 60000;
    await timeoutForAutoMod(message, flood >= CONFIG.floodCount ? "Message flood" : "Repeated messages", duration);
    return true;
  }
  return false;
}
