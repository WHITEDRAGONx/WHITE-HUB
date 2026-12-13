import { ChannelType, EmbedBuilder } from "discord.js";

async function findTextChannel(guild, name) {
  const cached = guild.channels.cache.find((channel) => channel?.type === ChannelType.GuildText && channel.name === name);
  if (cached) return cached;
  const all = await guild.channels.fetch();
  return all.find((channel) => channel?.type === ChannelType.GuildText && channel.name === name) || null;
}

export async function auditLog(guild, title, description, color = 0xC9A227) {
  const channel = await findTextChannel(guild, "mod-logs");
  if (!channel) {
    console.log("[AUDIT] " + title + ": " + description);
    return;
  }
  const embed = new EmbedBuilder().setColor(color).setTitle(title).setDescription(description.slice(0, 4000)).setTimestamp();
  await channel.send({ embeds: [embed] }).catch((error) => console.error("Moderation log failed:", error.message));
}

export async function sendAutoModAlert(guild, title, description) {
  const channel = await findTextChannel(guild, "automod-alerts");
  if (!channel) {
    console.log("[AUTOMOD] " + title + ": " + description);
    return;
  }
  const embed = new EmbedBuilder().setColor(0xD97706).setTitle(title).setDescription(description.slice(0, 4000)).setTimestamp();
  await channel.send({ embeds: [embed] }).catch((error) => console.error("AutoMod log failed:", error.message));
}
