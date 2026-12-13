import { PermissionFlagsBits } from "discord.js";
import { CONFIG, isOwner, isModerator, cleanReason, parseUserId, parseDuration, formatDuration } from "./config.js";
import { auditLog } from "./logging.js";
import { setupServer } from "./setup.js";

async function requireOwner(message) {
  if (isOwner(message.author.id)) return true;
  await message.reply("This command is restricted to the WHITE HUB owner.");
  return false;
}

async function requireModerator(message) {
  if (isModerator(message.member)) return true;
  await message.reply("You do not have permission to use this moderation command.");
  return false;
}

export async function handleCommand(message, client) {
  if (!message.content.startsWith(CONFIG.prefix)) return;
  const content = message.content.slice(CONFIG.prefix.length).trim();
  if (!content) return;

  const [commandRaw, ...args] = content.split(/\s+/);
  const command = commandRaw.toLowerCase();
  const guild = message.guild;

  if (command === "help") {
    await message.reply([
      "**WHITE HUB Discord Manager**",
      "+help — show this help",
      "+status — bot status",
      "+setup — create/organize server channels (owner only)",
      "+ban @user reason — ban a member (owner only)",
      "+unban USER_ID reason — unban (owner only)",
      "+kick @user reason — kick a member (moderators)",
      "+timeout @user 10m reason — timeout (moderators)",
      "+untimeout @user reason — remove timeout (moderators)",
      "+warn @user reason — warn and log (moderators)",
      "+purge 20 — delete recent messages (moderators)",
      "+lock / +unlock — lock or unlock this channel (Manage Channels)",
      "+slowmode 5 — set slowmode in seconds (Manage Channels)",
      "Moderation commands are restricted to #staff-commands.",
    ].join("\n"));
    return;
  }

  if (command === "status") {
    await message.reply("WHITE HUB Discord Manager is online.\nGuild: **" + guild.name + "**\nUptime: **" + Math.floor(process.uptime()) + "s**\nPrefix: " + CONFIG.prefix);
    return;
  }

  if (command === "setup") {
    if (!(await requireOwner(message))) return;
    await setupServer(message, client);
    return;
  }

  if (command === "ban") {
    if (!(await requireOwner(message))) return;
    if (message.channel.name !== "staff-commands") {
      await message.reply("Use this command in #staff-commands.");
      return;
    }
    const targetId = parseUserId(args[0]);
    if (!/^\d{17,20}$/.test(targetId)) {
      await message.reply("Usage: +ban @user reason");
      return;
    }
    const reason = cleanReason(args.slice(1).join(" "));
    const target = await guild.members.fetch(targetId).catch(() => null);
    if (target && (target.id === CONFIG.ownerId || target.id === client.user.id || target.id === guild.ownerId)) {
      await message.reply("I will not ban the server owner, bot account, or configured WHITE HUB owner.");
      return;
    }
    if (target && !target.bannable) {
      await message.reply("I cannot ban this member. Check the bot role hierarchy and Ban Members permission.");
      return;
    }
    try {
      await guild.members.ban(targetId, { reason: "By " + message.author.tag + ": " + reason });
      await message.reply("Banned <@" + targetId + ">. Reason: " + reason);
      await auditLog(guild, "Member banned", "Target: <@" + targetId + "> (" + targetId + ")\nBy: " + message.author.tag + "\nReason: " + reason, 0xDC2626);
    } catch (error) {
      await message.reply("Ban failed: " + error.message);
    }
    return;
  }

  if (command === "unban") {
    if (!(await requireOwner(message))) return;
    if (message.channel.name !== "staff-commands") {
      await message.reply("Use this command in #staff-commands.");
      return;
    }
    const targetId = parseUserId(args[0]);
    if (!/^\d{17,20}$/.test(targetId)) {
      await message.reply("Usage: +unban USER_ID reason");
      return;
    }
    const reason = cleanReason(args.slice(1).join(" "));
    try {
      await guild.members.unban(targetId, "By " + message.author.tag + ": " + reason);
      await message.reply("Unbanned user ID " + targetId + ".");
      await auditLog(guild, "Member unbanned", "Target ID: " + targetId + "\nBy: " + message.author.tag + "\nReason: " + reason);
    } catch (error) {
      await message.reply("Unban failed: " + error.message);
    }
    return;
  }

  const moderationCommands = new Set(["kick", "timeout", "untimeout", "warn", "purge", "lock", "unlock", "slowmode"]);
  if (!moderationCommands.has(command)) return;
  if (!(await requireModerator(message))) return;
  if (message.channel.name !== "staff-commands") {
    await message.reply("Use moderation commands in #staff-commands.");
    return;
  }

  if (["lock", "unlock", "slowmode"].includes(command)
    && !message.member.permissions.has(PermissionFlagsBits.ManageChannels)
    && !isOwner(message.author.id)) {
    await message.reply("This command requires the Manage Channels permission.");
    return;
  }

  if (command === "kick") {
    const targetId = parseUserId(args[0]);
    const reason = cleanReason(args.slice(1).join(" "));
    const target = await guild.members.fetch(targetId).catch(() => null);
    if (!target || target.id === guild.ownerId || target.id === CONFIG.ownerId || target.id === client.user.id || !target.kickable) {
      await message.reply("Target not found or cannot be kicked. Check the role hierarchy.");
      return;
    }
    await target.kick("By " + message.author.tag + ": " + reason);
    await message.reply("Kicked **" + target.user.tag + "**. Reason: " + reason);
    await auditLog(guild, "Member kicked", "Target: " + target.user.tag + " (" + target.id + ")\nBy: " + message.author.tag + "\nReason: " + reason, 0xD97706);
    return;
  }

  if (command === "timeout") {
    const targetId = parseUserId(args[0]);
    const durationMs = parseDuration(args[1]);
    const reason = cleanReason(args.slice(2).join(" "));
    const target = await guild.members.fetch(targetId).catch(() => null);
    if (!target || target.id === guild.ownerId || target.id === CONFIG.ownerId || !target.moderatable || !durationMs) {
      await message.reply("Usage: +timeout @user 10m reason (duration: 5s–28d). Target must be below the bot role.");
      return;
    }
    await target.timeout(durationMs, "By " + message.author.tag + ": " + reason);
    await message.reply("Timed out **" + target.user.tag + "** for " + formatDuration(durationMs) + ".");
    await auditLog(guild, "Member timed out", "Target: " + target.user.tag + " (" + target.id + ")\nDuration: " + formatDuration(durationMs) + "\nBy: " + message.author.tag + "\nReason: " + reason, 0xD97706);
    return;
  }

  if (command === "untimeout") {
    const targetId = parseUserId(args[0]);
    const reason = cleanReason(args.slice(1).join(" "));
    const target = await guild.members.fetch(targetId).catch(() => null);
    if (!target || !target.moderatable || target.id === CONFIG.ownerId || target.id === guild.ownerId) {
      await message.reply("Target not found or cannot be moderated.");
      return;
    }
    await target.timeout(null, "Timeout removed by " + message.author.tag + ": " + reason);
    await message.reply("Timeout removed for **" + target.user.tag + "**.");
    await auditLog(guild, "Timeout removed", "Target: " + target.user.tag + " (" + target.id + ")\nBy: " + message.author.tag + "\nReason: " + reason);
    return;
  }

  if (command === "warn") {
    const targetId = parseUserId(args[0]);
    const reason = cleanReason(args.slice(1).join(" "));
    const target = await guild.members.fetch(targetId).catch(() => null);
    if (!target || target.user.bot || target.id === CONFIG.ownerId || target.id === guild.ownerId) {
      await message.reply("Target not found or cannot be warned.");
      return;
    }
    const key = guild.id + ":" + target.id;
    const count = (client.warnCounts.get(key) || 0) + 1;
    client.warnCounts.set(key, count);
    await target.send("You received a warning in **" + guild.name + "**.\nReason: " + reason).catch(() => {});
    await message.reply("Warning issued to **" + target.user.tag + "**. Session warning count: " + count + ".");
    await auditLog(guild, "Member warned", "Target: " + target.user.tag + " (" + target.id + ")\nWarning count (since this process started): " + count + "\nBy: " + message.author.tag + "\nReason: " + reason, 0xD97706);
    return;
  }

  if (command === "purge") {
    const amount = Number(args[0]);
    const botMember = guild.members.me;
    if (!Number.isInteger(amount) || amount < 1 || amount > 100 || !botMember || !message.channel.permissionsFor(botMember).has(PermissionFlagsBits.ManageMessages)) {
      await message.reply("Usage: +purge 20 (1–100). The bot needs Manage Messages.");
      return;
    }
    const deleted = await message.channel.bulkDelete(amount, true);
    const response = await message.channel.send("Deleted **" + deleted.size + "** recent messages.");
    await new Promise((resolve) => setTimeout(resolve, 5000));
    await response.delete().catch(() => {});
    await auditLog(guild, "Messages purged", deleted.size + " message(s) removed in <#" + message.channel.id + "> by " + message.author.tag + ".");
    return;
  }

  if (command === "lock" || command === "unlock") {
    const locked = command === "lock";
    await message.channel.permissionOverwrites.edit(guild.roles.everyone, { SendMessages: locked ? false : true });
    await message.reply(locked ? "Channel locked for @everyone." : "Channel unlocked for @everyone.");
    await auditLog(guild, locked ? "Channel locked" : "Channel unlocked", "Channel: <#" + message.channel.id + ">\nBy: " + message.author.tag);
    return;
  }

  if (command === "slowmode") {
    const seconds = Number(args[0]);
    if (!Number.isInteger(seconds) || seconds < 0 || seconds > 21600) {
      await message.reply("Usage: +slowmode 5 (0–21600 seconds).");
      return;
    }
    await message.channel.setRateLimitPerUser(seconds, "By " + message.author.tag);
    await message.reply("Slowmode set to **" + seconds + " second(s)**.");
    await auditLog(guild, "Slowmode changed", "Channel: <#" + message.channel.id + ">\nValue: " + seconds + "s\nBy: " + message.author.tag);
  }
}
