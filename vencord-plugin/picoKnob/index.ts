import definePlugin, { PluginNative } from "@utils/types";
import { ChannelStore, GuildMemberStore, SelectedChannelStore, UsernameUtils, UserStore, VoiceStateStore } from "@webpack/common";

const Native = VencordNative.pluginHelpers.PicoKnob as PluginNative<typeof import("./native")>;
const speaking = new Set<string>();
let timer: ReturnType<typeof setInterval> | undefined;

/** Sends who is in your voice call to spotify.ps1 on this PC, and nowhere else. */
function send() {
    const id = SelectedChannelStore.getVoiceChannelId();
    const channel = id ? ChannelStore.getChannel(id) : null;
    if (!channel) speaking.clear();
    const people = !channel ? [] : Object.values(VoiceStateStore.getVoiceStatesForChannel(channel.id)).map((s: any) => {
        const user = UserStore.getUser(s.userId);
        return {
            id: s.userId,
            name: GuildMemberStore.getNick(channel.guild_id, s.userId) ?? (user ? UsernameUtils.getName(user) : "?"),
            me: s.userId === UserStore.getCurrentUser()?.id,
            serverMute: s.mute || s.suppress,
            serverDeaf: s.deaf,
            selfMute: s.selfMute,
            selfDeaf: s.selfDeaf,
            speaking: speaking.has(s.userId)
        };
    });
    Native.sendCall(JSON.stringify({ id: channel?.id ?? "", channel: channel ? channel.name || "Call" : "", people }));
}

export default definePlugin({
    name: "PicoKnob",
    description: "Shows your voice call on the pico-knob screen",
    authors: [{ name: "gun4qmm7h", id: 0n }],
    enabledByDefault: true,

    flux: {
        VOICE_STATE_UPDATES: send,
        VOICE_CHANNEL_SELECT() { setTimeout(send, 0); }, // after the stores change
        SPEAKING({ userId, speakingFlags, context }: { userId: string; speakingFlags: number; context: string; }) {
            if (context !== "default") return; // not the sound of a screen share
            const now = (speakingFlags & 1) !== 0;
            if (now === speaking.has(userId)) return;
            now ? speaking.add(userId) : speaking.delete(userId);
            send();
        }
    },

    start() { timer = setInterval(send, 15000); },
    stop() { clearInterval(timer); speaking.clear(); }
});
