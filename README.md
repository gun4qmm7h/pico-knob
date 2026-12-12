# pico-knob

A Raspberry Pi Pico 2 W with the screen and knob from an Ender 3 V2. It works as a USB media controller.

- Turn the knob: PC volume.
- Press the knob: play/pause.
- The screen shows the current Spotify song.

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
| Blue | buzzer | GP5 (7) |
| Black | 5V | VBUS (40) |

## Install

1. Flash CircuitPython on the Pico.
2. Copy `code.py` to the `CIRCUITPY` drive.
3. On the PC, run `powershell -ExecutionPolicy Bypass -File spotify.ps1` and leave it running.
