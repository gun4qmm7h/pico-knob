// Spicetify extension for pico-knob: spotify.ps1 reads and sets the volume through it,
// so Spotify's window never comes to the front.
(function picoVolume() {
    if (!window.Spicetify?.Player?.setVolume) return setTimeout(picoVolume, 300);
    function connect() {
        const socket = new WebSocket("ws://localhost:8766/");
        let last;
        const timer = setInterval(() => {
            const volume = Math.round(Spicetify.Player.getVolume() * 100);
            if (socket.readyState === 1 && volume !== last) socket.send(String((last = volume)));
        }, 200);
        socket.onmessage = (event) => {
            const volume = Number(event.data);
            if (volume >= 0 && volume <= 100) Spicetify.Player.setVolume(volume / 100);
        };
        socket.onclose = () => { clearInterval(timer); setTimeout(connect, 2000); };
    }
    connect();
})();
