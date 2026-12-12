# pico-knob

A Raspberry Pi Pico 2 W with the screen and knob from an Ender 3 V2. It works as a USB media controller.

- Turn the knob to select Prev, Play/Pause, Next or Volume. Press to run it. While `spotify.ps1` runs, the buttons control Spotify only, not YouTube or other players.
- Select Volume and press: turning now changes Spotify's own volume. Press again to leave. This needs the Spicetify extension `pico-volume.js`, so the Spotify window stays where it is.
- The screen shows the Spotify cover art, song, time, Spotify volume and synced lyrics.
- Lyrics come from lrclib.net. It receives the song title, artist and length.

## Wiring

Colours are for the stock ribbon cable. Check them with a multimeter first. Pin 1 is at the USB end. From the underside, left and right are mirrored.

| Ribbon | Signal | Pico pin |
|---|---|---|
| Orange | screen RX | GP0 (1) |
| Yellow | screen TX | GP1 (2) |
| White | GND | GND (3 or 38) |
| Grey | knob A | GP2 (4) |
| Purple | knob B | GP3 (5) |
| Green | knob press | GP4 (6) |
| Blue | buzzer | not connected |
| Black | 5V | VBUS (40) |

## Install

1. Flash CircuitPython on the Pico.
2. Copy `code.py` to the `CIRCUITPY` drive.
3. On the PC, run `powershell -ExecutionPolicy Bypass -File spotify.ps1` and leave it running.
4. Install the volume extension (needs [Spicetify](https://spicetify.app)). Copy `pico-volume.js` to `%APPDATA%\spicetify\Extensions`, then run `spicetify config extensions pico-volume.js` and `spicetify apply`. `spicetify apply` restarts Spotify.
