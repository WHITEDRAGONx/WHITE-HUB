import { ChannelType, PermissionFlagsBits } from "discord.js";
import { CONFIG } from "./config.js";
import { auditLog } from "./logging.js";

async function ensureCategory(guild, name, permissionOverwrites) {
  let channel = guild.channels.cache.find((item) => item?.type === ChannelType.GuildCategory && item.name === name);
  if (!channel) channel = await guild.channels.create({ name, type: ChannelType.GuildCategory, ...(permissionOverwrites ? { permissionOverwrites } : {}) });
  return channel;
}

async function ensureTextChannel(guild, name, parent, options = {}) {
  let channel = guild.channels.cache.find((item) => item?.type === ChannelType.GuildText && item.name === name);
  let created = false;
  if (!channel) {
    channel = await guild.channels.create({
      name,
      type: ChannelType.GuildText,
      parent: parent.id,
      topic: options.topic || undefined,
      ...(options.readOnly ? { permissionOverwrites: [{ id: guild.roles.everyone.id, deny: [PermissionFlagsBits.SendMessages] }] } : {}),
    });
    created = true;
  } else if (channel.parentId !== parent.id) {
    await channel.setParent(parent.id, { lockPermissions: false });
    channel = await guild.channels.fetch(channel.id);
  }
  return { channel, created };
}

export async function setupServer(message, client) {
  const guild = message.guild;
  await guild.channels.fetch();
  const me = guild.members.me || await guild.members.fetchMe();
  if (!me.permissions.has(PermissionFlagsBits.ManageChannels) || !me.permissions.has(PermissionFlagsBits.ManageRoles)) {
    await message.reply("I need Manage Channels and Manage Roles to run setup. Give these permissions to the bot role, then try +setup again.");
    return;
  }

  let moderatorRole = CONFIG.moderatorRoleId ? await guild.roles.fetch(CONFIG.moderatorRoleId).catch(() => null) : null;
  moderatorRole ||= guild.roles.cache.find((role) => role.name === "WHITE HUB Moderator");
  if (!moderatorRole) {
    moderatorRole = await guild.roles.create({
      name: "WHITE HUB Moderator",
      color: 0xC9A227,
      hoist: true,
      mentionable: false,
      permissions: [
        PermissionFlagsBits.ViewChannel,
        PermissionFlagsBits.SendMessages,
        PermissionFlagsBits.ReadMessageHistory,
        PermissionFlagsBits.ManageMessages,
        PermissionFlagsBits.ModerateMembers,
        PermissionFlagsBits.KickMembers,
      ],
      reason: "WHITE HUB Discord Manager setup",
    });
  }

  const staff = await ensureCategory(guild, "STAFF", [
    { id: guild.roles.everyone.id, deny: [PermissionFlagsBits.ViewChannel] },
    { id: moderatorRole.id, allow: [PermissionFlagsBits.ViewChannel, PermissionFlagsBits.SendMessages, PermissionFlagsBits.ReadMessageHistory] },
    { id: client.user.id, allow: [PermissionFlagsBits.ViewChannel, PermissionFlagsBits.SendMessages, PermissionFlagsBits.ReadMessageHistory] },
  ]);
  // Enforce privacy on an existing STAFF category without deleting unrelated overwrites.
  await staff.permissionOverwrites.edit(guild.roles.everyone.id, { ViewChannel: false });
  await staff.permissionOverwrites.edit(moderatorRole.id, { ViewChannel: true, SendMessages: true, ReadMessageHistory: true });
  await staff.permissionOverwrites.edit(client.user.id, { ViewChannel: true, SendMessages: true, ReadMessageHistory: true });

  const info = await ensureCategory(guild, "INFORMACOES");
  const community = await ensureCategory(guild, "COMUNIDADE");
  const hub = await ensureCategory(guild, "WHITE HUB");
  const channels = [
    [info, "welcome", true, "Welcome to WHITE HUB."],
    [info, "rules", true, "Server rules and guidelines."],
    [info, "announcements", true, "Official WHITE HUB announcements."],
    [info, "updates", true, "Updates and release notes."],
    [community, "general", false, "Community discussion."],
    [community, "media", false, "Share screenshots, clips and media."],
    [community, "off-topic", false, "Talk about anything else."],
    [hub, "hub-commands", false, "WHITE HUB bot commands and account controls."],
    [hub, "hub-status", false, "WHITE HUB service status and notices."],
    [hub, "support", false, "Get help with WHITE HUB."],
    [hub, "bug-reports", false, "Report bugs with useful details."],
    [staff, "staff-chat", false, "Private staff discussion."],
    [staff, "staff-commands", false, "Private moderation command channel."],
    [staff, "mod-logs", false, "Moderation action log."],
    [staff, "reports", false, "Private member reports."],
    [staff, "automod-alerts", false, "Automatic spam and safety alerts."],
  ];

  let created = 0;
  let reused = 0;
  for (const [parent, name, readOnly, topic] of channels) {
    const result = await ensureTextChannel(guild, name, parent, { readOnly, topic });
    if (result.created) created += 1;
    else reused += 1;
    if (parent.id === staff.id) {
      await result.channel.permissionOverwrites.edit(guild.roles.everyone.id, { ViewChannel: false });
      await result.channel.permissionOverwrites.edit(moderatorRole.id, { ViewChannel: true, SendMessages: true, ReadMessageHistory: true });
      await result.channel.permissionOverwrites.edit(client.user.id, { ViewChannel: true, SendMessages: true, ReadMessageHistory: true });
    }
    if (readOnly) await result.channel.permissionOverwrites.edit(guild.roles.everyone.id, { SendMessages: false });
  }

  await message.reply({
    content: "**WHITE HUB setup complete.**\nCreated: **" + created + "** channels\nExisting channels reused/organized: **" + reused + "**\nModerator role: <@&" + moderatorRole.id + ">\n\nAssign trusted people to this role manually. It has no Ban Members or Administrator permission. +ban remains owner-only.",
    allowedMentions: { roles: [moderatorRole.id] },
  });
  await auditLog(guild, "Server structure configured", "Setup requested by " + message.author.tag + " (" + message.author.id + "). Created " + created + " channel(s); reused/organized " + reused + ".");
}
