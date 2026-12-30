// Spicetify extension for pico-knob: spotify.ps1 reads and sets the volume through it,
// so Spotify's window never comes to the front.
(function picoVolume() {
    if (!window.Spicetify?.Player?.setVolume) return setTimeout(picoVolume, 300);
    function connect() {
        const socket = new WebSocket("ws://localhost:8766/");
        socket.onmessage = (event) => {
            if (event.data === "?") return socket.send(String(Math.round(Spicetify.Player.getVolume() * 100)));
            const volume = Number(event.data);
            if (volume >= 0 && volume <= 100) Spicetify.Player.setVolume(volume / 100);
        };
        // No timers here: Spotify slows them to about one a minute while its window is covered.
        // A refused connection takes about 2 s, so this does not retry too fast.
        socket.onclose = connect;
    }
    connect();
})();
