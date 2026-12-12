import board, busio, keypad, rotaryio, supervisor, sys, time, usb_hid

# Ender 3 V2 DWIN screen on UART0, knob on GP2/GP3, knob press on GP4.
uart = busio.UART(board.GP0, board.GP1, baudrate=115200, timeout=0)
# Counted in hardware, so no knob step is lost while the screen draws.
knob = rotaryio.IncrementalEncoder(board.GP2, board.GP3)
button = keypad.Keys((board.GP4,), value_when_pressed=False, pull=True)

cc = next(d for d in usb_hid.devices if d.usage_page == 0x0C and d.usage == 0x01)
PREV, PLAY, NEXT = 0xB6, 0xCD, 0xB5

def key(code):
    cc.send_report(bytes([code, 0]))
    cc.send_report(bytes([0, 0]))

WHITE, GREY, DARK, GREEN, BLACK = 0xFFFF, 0xBDF7, 0x3186, 0x1DCA, 0x0000
TAIL = b"\xCC\x33\xC3\x3C"
def word(v): return bytes((v >> 8, v & 255))
def send(*parts): uart.write(b"\xAA" + b"".join(parts) + TAIL)
def rect(x0, y0, x1, y1, color): send(b"\x05\x01", word(color), word(x0), word(y0), word(x1), word(y1))
def text(x, y, s, size, fg=WHITE, bg=None):  # bg None: transparent
    flags = size if bg is None else 0x40 | size
    send(b"\x11", bytes((flags,)), word(fg), word(bg or 0), word(x), word(y), s.encode())
def frame(x0, y0, x1, y1, color): send(b"\x05\x00", word(color), word(x0), word(y0), word(x1), word(y1))

def mix(top, bottom, i, n):
    """RGB565 color i of n steps from top to bottom."""
    out = 0
    for shift, mask in ((11, 31), (5, 63), (0, 31)):
        a, b = (top >> shift) & mask, (bottom >> shift) & mask
        out |= (a + (b - a) * i // n) << shift
    return out

background = [BLACK, BLACK]  # top and bottom color, from the cover
def paint(x0, y0, x1, y1):
    """Fill an area with its part of the background gradient."""
    y = y0
    while y <= y1:
        end = min(y1, y | 3)  # 4 px bands, the same ones on every repaint
        rect(x0, y, x1, end, mix(background[0], background[1], y // 4, 67))
        y = end + 1

def wrap(s, n):
    """Split s into two lines of at most n characters, at a space when possible."""
    if len(s) <= n:
        return s, ""
    cut = s.rfind(" ", 0, n + 1)
    if cut <= 0:
        cut = n
    rest = s[cut:].strip()
    return s[:cut], rest if len(rest) <= n else rest[:n - 2] + ".."

def mmss(sec):
    return "%d:%02d" % (sec // 60, sec % 60)

def runs(colors):
    """Yield (start, end, color) for each run of one color."""
    start = 0
    for i in range(1, len(colors) + 1):
        if i == len(colors) or colors[i] != colors[start]:
            yield start, i, colors[start]
            start = i

# The screen boots slower than the Pico: wait for its "OK" (or 10 s) before drawing.
for _ in range(50):
    send(b"\x00")
    time.sleep(0.2)
    if b"OK" in (uart.read(32) or b""):
        break

send(b"\x34\x5A\xA5\x00")  # landscape, 480 x 272
BUTTONS = ("Prev", "Play", "Next", "Volume")
selected, adjusting, playing = 1, False, False

def button_draw(i):
    x = 16 + i * 114
    label = "Pause" if i == 1 and playing else BUTTONS[i]
    fill = None
    if i == selected:
        fill = WHITE if adjusting else GREEN  # white: the knob changes volume now
    if fill is None:
        paint(x, 216, x + 105, 259)
        frame(x, 216, x + 105, 259, GREY)
        text(x + 53 - len(label) * 6, 226, label, 3)
    else:
        rect(x, 216, x + 105, 259, fill)
        text(x + 53 - len(label) * 6, 226, label, 3, BLACK, fill)

def buttons():
    for i in range(4):
        button_draw(i)

# Last drawn values: draw only what changed.
shown = {}

def redraw():
    paint(0, 0, 479, 271)
    rect(0, 0, 479, 5, GREEN)
    text(16, 16, "NOW PLAYING", 2, GREEN)
    rect(16, 44, 175, 203, DARK)  # cover art
    buttons()
    shown.clear()  # the next song line draws the text again
def changed(name, value):
    if shown.get(name) == value:
        return False
    shown[name] = value
    return True

def handle(line):
    global playing
    f = line.split("\t")
    if f[0] == "G" and len(f) == 3:
        colors = [int(f[1], 16), int(f[2], 16)]
        if colors != background:
            background[:] = colors
            redraw()
    elif f[0] == "C" and len(f) == 3 and len(f[2]) == 160:
        row = int(f[1])
        if not 0 <= row < 40:
            return
        y = 44 + row * 4
        for a, b, c in runs([int(f[2][i:i + 4], 16) for i in range(0, 160, 4)]):
            rect(16 + a * 4, y, 15 + b * 4, y + 3, c)
            time.sleep(0.001)  # give the screen time to draw
    elif f[0] == "S" and len(f) == 8:
        title, artist = f[1], f[2]
        now, pos, length, vol = f[3] == "1", int(f[4]), int(f[5]), int(f[6])
        if changed("title", title):
            paint(192, 46, 471, 73)
            text(192, 46, title if len(title) <= 19 else title[:17] + "..", 4)
        if changed("artist", artist):
            paint(192, 76, 463, 99)
            text(192, 76, artist[:22], 3, GREY)
        if changed("lyric", f[7]):
            first, second = wrap(f[7], 22)
            paint(192, 110, 463, 163)
            text(192, 112, first, 3, GREEN)
            text(192, 138, second, 3, GREEN)
        if changed("vol", vol):
            paint(384, 16, 463, 35)
            text(384, 16, "%8s" % ("VOL --" if vol < 0 else "VOL %d%%" % vol), 2, GREY)
        if changed("pos", (pos, length)):
            paint(192, 186, 251, 205)
            paint(404, 186, 463, 205)
            text(192, 186, mmss(pos), 2)
            text(404, 186, "%6s" % mmss(length), 2, GREY)
        width = min(272, 272 * pos // length) if length > 0 else 0
        if changed("bar", width):
            if width:
                rect(192, 170, 191 + width, 177, GREEN)
            if width < 272:
                rect(192 + width, 170, 463, 177, DARK)
        if now != playing:
            playing = now
            button_draw(1)

# spotify.ps1 sends tab separated lines over the USB serial port.
line = ""
def read_serial():
    global line
    while supervisor.runtime.serial_bytes_available:
        c = sys.stdin.read(1)
        if c != "\n":
            line = (line + c)[:200]
            continue
        try:
            handle(line)
        except ValueError:  # a line cut off while the Pico started
            pass
        line = ""
        return  # one line per pass, so the knob stays responsive

redraw()
print("hello")  # spotify.ps1 then sends the cover art again
last = knob.position
while True:
    read_serial()
    position = knob.position
    step = last - position  # this knob counts down when turned clockwise
    last = position
    if step:
        if adjusting:
            print("vol %d" % step)  # USB volume keys are global: the PC changes Spotify only
        else:
            old, selected = selected, max(0, min(3, selected + step))
            if old != selected:
                button_draw(old)
                button_draw(selected)
    event = button.events.get()
    if event and event.pressed:
        if selected == 3:
            adjusting = not adjusting
            button_draw(3)
        else:
            key((PREV, PLAY, NEXT)[selected])
