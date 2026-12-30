import definePlugin, { PluginNative } from "@utils/types";
import { ApplicationStreamingStore, ChannelStore, GuildMemberStore, SelectedChannelStore, UsernameUtils, UserStore, VoiceStateStore } from "@webpack/common";

const changed = () => send();
const Native = VencordNative.pluginHelpers.PicoKnob as PluginNative<typeof import("./native")>;
const speaking = new Set<string>();
let timer: ReturnType<typeof setInterval> | undefined;
let last = "";

/** Sends who is in your voice call to spotify.ps1 on this PC, and nowhere else. */
function send(repeat = false) {
    const id = SelectedChannelStore.getVoiceChannelId();
    const channel = id ? ChannelStore.getChannel(id) : null;
    if (!channel) speaking.clear();
    const name = (id: string) => {
        const user = UserStore.getUser(id);
        return GuildMemberStore.getNick(channel!.guild_id, id) ?? (user ? UsernameUtils.getName(user) : "?");
    };
    const people = !channel ? [] : Object.values(VoiceStateStore.getVoiceStatesForChannel(channel.id)).map((s: any) => {
        return {
            id: s.userId,
            name: name(s.userId),
            serverMute: s.mute || s.suppress,
            serverDeaf: s.deaf,
            selfMute: s.selfMute,
            selfDeaf: s.selfDeaf,
            live: !!s.selfStream,
            camera: s.selfVideo,
            speaking: speaking.has(s.userId)
        };
    });
    const mine = channel && ApplicationStreamingStore.getCurrentUserActiveStream();
    const me = UserStore.getCurrentUser()?.id;
    const viewers = mine ? ApplicationStreamingStore.getViewerIds(mine).filter(id => id !== me).map(name) : null;
    const body = JSON.stringify({ id: channel?.id ?? "", channel: channel ? channel.name || "Call" : "", viewers, people });
    if (body === last && !repeat) return;
    last = body;
    Native.sendCall(body);
}

export default definePlugin({
    name: "PicoKnob",
    description: "Shows your voice call on the pico-knob screen",
    authors: [{ name: "gun4qmm7h", id: 0n }],
    enabledByDefault: true,

    flux: {
        VOICE_STATE_UPDATES: changed,
        VOICE_CHANNEL_SELECT() { setTimeout(changed, 0); }, // after the stores change
        SPEAKING({ userId, speakingFlags, context }: { userId: string; speakingFlags: number; context: string; }) {
            if (context !== "default") return; // not the sound of a screen share
            const now = (speakingFlags & 1) !== 0;
            if (now === speaking.has(userId)) return;
            now ? speaking.add(userId) : speaking.delete(userId);
            send();
        }
    },

    start() {
        timer = setInterval(() => send(true), 15000);
        ApplicationStreamingStore.addChangeListener(changed); // a share or its viewers changed
    },
    stop() {
        clearInterval(timer);
        ApplicationStreamingStore.removeChangeListener(changed);
        speaking.clear();
    }
});
