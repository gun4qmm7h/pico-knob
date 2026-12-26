# pico-knob

A Spotify "now playing" screen and control knob. It uses a Raspberry Pi Pico 2 W and the screen and knob from a Creality Ender 3 V2 3D printer. It connects to a Windows PC with one USB cable.

![Example screen playing a song](screen.png)

Example screen, drawn by the program on a PC. The lyric lines are placeholder text.

## What it does

- Shows the cover art, song, artist, time and synced lyrics. A rough cover appears first, then the sharp one.
- Takes its background color from the cover.
- Turn the knob to select Prev, Play/Pause, Next or Volume. Press to run it.
- The buttons control Spotify only, not YouTube or other players.
- Select Volume and press: turning now changes Spotify's own volume. The bar goes from gray to white. At 100 it turns green and shows MAX.
- Hold the knob for one second to turn the screen off or on. Press again to leave.
- Spotify's window does not come to the front when the volume changes.

## What you need

- Raspberry Pi **Pico 2 W** (or Pico 2). Do not use the first Pico (RP2040): its pins are not made for the 5 V signals of this screen.
- Ender 3 V2 screen with knob, and its ribbon cable (the DWIN screen).
- A micro USB **data** cable.
- Windows 10 or 11, the Spotify desktop app, and [Spicetify](https://spicetify.app).
- No soldering on the screen. No buzzer: this project makes no sound.

## Wiring

Disconnect USB before you touch the wires. Ribbon colors can be different on your cable, so check each wire with a multimeter first.

| Ribbon color | Screen signal | Pico pin number | Pico name |
|---|---|---|---|
| Orange | screen RX | 1 | GP0 |
| Yellow | screen TX | 2 | GP1 |
| White | ground | 38 or 3 | GND |
| Grey | knob A | 4 | GP2 |
| Purple | knob B | 5 | GP3 |
| Green | knob push | 6 | GP4 |
| Blue | buzzer | not connected | |
| Black | 5 V | 40 | VBUS |

Hold the Pico with the **USB socket at the top**. The picture shows both sides. Use the side that you see while you connect the wires.

![Wiring on the front and the back of the Pico 2 W, with the USB socket at the top](wiring.png)

Keep bare wire ends away from the small test pads near the USB socket.

## Setup

### 1. Put CircuitPython on the Pico

1. Download CircuitPython for the Pico 2 W from [circuitpython.org](https://circuitpython.org/board/raspberry_pi_pico2_w/).
2. Hold the BOOTSEL button and plug in the USB cable.
3. Copy the `.uf2` file to the `RP2350` drive. A `CIRCUITPY` drive appears.

### 2. Copy the Pico program

Copy `pico_knob.py` and `code.py` to the `CIRCUITPY` drive. No extra libraries are needed. The screen starts after about 10 seconds.

### 3. Install the volume extension

`pico-volume.js` is a small Spicetify extension. In PowerShell, from this folder:

```powershell
Copy-Item pico-volume.js "$env:APPDATA\spicetify\Extensions\"
```

```powershell
spicetify config extensions pico-volume.js
```

```powershell
spicetify apply
```

`spicetify apply` restarts Spotify. If Spicetify is new on your PC, run `spicetify backup apply` first. Run `spicetify apply` again after a Spotify update.

### 4. Run the PC script

```powershell
powershell -ExecutionPolicy Bypass -File spotify.ps1
```

Leave the window open. A second copy stops with a message.

To start the script when you sign in, press Win+R, type `shell:startup`, and make a shortcut there with this target (change the path):

```text
powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "C:\path\to\pico-knob\spotify.ps1"
```

## How it works

- `pico_knob.py` (Pico) draws the screen and reads the knob.
- `code.py` (Pico) runs `pico_knob.py` and starts it again if it stops.
- `spotify.ps1` (PC) reads the current song from Windows and sends it to the Pico over USB serial.
- The screen link is slow, so the PC plans the cover art: it picks 32 colors and sends rectangles.
- `pico-volume.js` (Spotify) talks to the script on `ws://localhost:8766`. The script accepts connections from the Spotify app only.

## Privacy

The script sends the song title, artist and length to [lrclib.net](https://lrclib.net) to get the lyrics. Nothing else leaves your PC.

## Problems

| Problem | What to do |
|---|---|
| Screen stays black | Make sure that `spotify.ps1` runs and that both `.py` files are on the Pico. Then check the black (pin 40) and white (pin 38 or 3) wires. |
| Knob does nothing | Check the 5 V wire, then grey, purple and green. |
| Volume shows `VOL --` | Run `spicetify apply` and restart the script. |
| Screen shows "Spotify is closed" | Open Spotify and play a song. |
| Script says access to the COM port is denied | Close the other copy of the script or the serial program. |
| Text shows without Japanese or other letters | The screen font has basic Latin letters only. |
