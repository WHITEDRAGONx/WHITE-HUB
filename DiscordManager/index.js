import { Client, GatewayIntentBits } from "discord.js";
import { CONFIG } from "./config.js";
import { handleAutoMod } from "./automod.js";
import { handleCommand } from "./commands.js";

const client = new Client({
  intents: [
    GatewayIntentBits.Guilds,
    GatewayIntentBits.GuildMessages,
    GatewayIntentBits.MessageContent,
  ],
});

client.warnCounts = new Map();

async function verifyGuildAccess() {
  const guild = client.guilds.cache.get(CONFIG.guildId) || await client.guilds.fetch(CONFIG.guildId);
  const me = guild.members.me || await guild.members.fetchMe();
  const expected = [
    "ViewChannel", "SendMessages", "ReadMessageHistory", "ManageMessages",
    "ManageChannels", "ManageRoles", "BanMembers", "KickMembers", "ModerateMembers",
  ];
  const missing = expected.filter((name) => !me.permissions.has(name));
  if (missing.length) console.warn("Missing bot permissions:", missing.join(", "));
  console.log("Connected to " + guild.name + " (" + guild.id + ").");
}

client.once("ready", async () => {
  console.log("WHITE HUB Discord Manager online as " + client.user.tag);
  console.log("Restricted to configured guild; owner-only commands enabled.");
  try {
    await verifyGuildAccess();
  } catch (error) {
    console.error("Could not access configured guild:", error.message);
  }
});

client.on("messageCreate", async (message) => {
  if (!message.guild || message.guild.id !== CONFIG.guildId || message.author.bot) return;
  try {
    if (await handleAutoMod(message)) return;
    await handleCommand(message, client);
  } catch (error) {
    console.error("Message handler error:", error);
    if (message.channel?.isTextBased()) {
      await message.reply("Command failed. Check bot permissions and role hierarchy.").catch(() => {});
    }
  }
});

client.on("error", (error) => console.error("Discord client error:", error));
process.on("unhandledRejection", (error) => console.error("Unhandled rejection:", error));

client.login(CONFIG.token);
