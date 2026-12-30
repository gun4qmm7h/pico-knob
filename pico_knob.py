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

TAIL = b"\xCC\x33\xC3\x3C"
uart.write(TAIL)  # a restart can cut a command in half: end it
def word(v): return bytes((v >> 8, v & 255))
dirty = False  # drawn, but not yet shown
off = False  # screen off: draw nothing
def send(*parts):
    global dirty
    if off:
        return
    dirty = True
    uart.write(b"\xAA" + b"".join(parts) + TAIL)

def show():
    """The screen can hold a small change back until this command (DWIN 0x3D)."""
    global dirty
    if dirty:
        send(b"\x3D")
        dirty = False
def rect(x0, y0, x1, y1, color): send(b"\x05\x01", word(color), word(x0), word(y0), word(x1), word(y1))
def frame(x0, y0, x1, y1, color): send(b"\x05\x00", word(color), word(x0), word(y0), word(x1), word(y1))
def text(x, y, s, size, color):  # transparent background
    send(b"\x11", bytes((size,)), word(color), word(0), word(x), word(y), s.encode())

def rgb(h): return ((h >> 8) & 0xF800) | ((h >> 5) & 0x07E0) | ((h >> 3) & 0x1F)

# All colors, so a new theme is a new table.
THEME = {
    "gradient": True, "flat": rgb(0x0A0A0A),
    "title": rgb(0xF5F5F5), "secondary": rgb(0x8C8C8C), "elapsed": rgb(0xBDBDBD), "lyric": rgb(0x1DB954),
    "progress": rgb(0x1DB954), "paused": rgb(0x8C8C8C), "track": rgb(0x3F2733),
    "button": rgb(0x2A1822), "icon": rgb(0xF5F5F5), "selected": rgb(0xF5F5F5), "selected_icon": rgb(0x0A0A0A),
    "dim_button": rgb(0x121212), "dim_icon": rgb(0x3A3A3A),
    "cover": rgb(0x181818), "cover_edge": rgb(0x262626),
    "volume_low": rgb(0x5A5A5A), "volume": rgb(0xF5F5F5), "volume_track": rgb(0x3F2733),
}
# Screen font numbers, named by character size.
F8x16, F10x20, F12x24, F14x28, F16x32, F32x64 = 1, 2, 3, 4, 5, 9

def mix(top, bottom, i, n):
    """RGB565 color i of n steps from top to bottom."""
    out = 0
    for shift, mask in ((11, 31), (5, 63), (0, 31)):
        a, b = (top >> shift) & mask, (bottom >> shift) & mask
        out |= (a + (b - a) * i // n) << shift
    return out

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

# The screen boots slower than the Pico: ask until it answers (or 10 s) before drawing.
# This screen answers AA 00, without the "OK" that other firmware adds.
for _ in range(100):
    send(b"\x00")
    time.sleep(0.1)
    if b"\xaa\x00" in (uart.read(32) or b""):
        break
time.sleep(0.3)

send(b"\x34\x5A\xA5\x00")  # landscape, 480 x 272
BACKLIGHT = bytes((0x30, 50 * 255 // 100))  # screen brightness: 50 percent
send(BACKLIGHT)  # backlight on: a restart can happen while it is off
# What the screen must show.
song = {"title": "", "artist": "", "playing": False, "pos": 0, "length": 0, "vol": -1, "lyric": "", "synced": True}
background = [THEME["flat"], THEME["flat"]]  # top and bottom color, from the cover
selected, adjusting, closed, has_art, stale = 1, False, False, False, True
shown = {}  # what is on the screen now: draw only the difference

def changed(name, value):
    if name in shown and shown[name] == value:
        return False
    shown[name] = value
    return True

def paint(x0, y0, x1, y1):
    """Fill an area with its part of the background: 8 px bands."""
    y = y0
    while y <= y1:
        end = min(y1, y | 7)
        color = THEME["flat"]
        if THEME["gradient"] and not closed:
            color = mix(background[0], background[1], (y // 8) * 8 + 4, 272)
        rect(x0, y, x1, end, color)
        y = end + 1

def draw_background():
    paint(0, 0, 479, 271)

def draw_cover():
    """Placeholder with a note. The real cover arrives as pixel rows."""
    rect(16, 16, 175, 175, THEME["cover"])
    frame(16, 16, 175, 175, THEME["cover_edge"])
    for box in ((76, 112, 99, 127), (96, 60, 99, 112), (100, 60, 115, 69), (112, 70, 119, 85)):
        rect(*box, THEME["dim_icon"])

def draw_text_block(name, box, lines):
    """lines: (x, y, string, size, color). Clears its own box first."""
    if changed(name, lines):
        paint(*box)
        for line in lines:
            text(*line)

def title_line(s):
    if len(s) <= 19:
        return 192, 16, s, F14x28, THEME["title"]
    if len(s) > 22:
        space = s.rfind(" ", 0, 20)
        s = s[:space if space > 0 else 19].rstrip() + ".."
    return 192, 18, s, F12x24, THEME["title"]

def lyric_lines():
    if not song["synced"]:
        return [(192, 88, "No synced lyrics", F12x24, THEME["secondary"])]
    first, second = wrap(song["lyric"], 22)
    return [(192, 88, first, F12x24, THEME["lyric"]), (192, 116, second, F12x24, THEME["lyric"])]

def draw_progress():
    """Draws only the new slice of the bar."""
    length = song["length"]
    width = min(272, 272 * song["pos"] // length) if length > 0 else 0
    color = THEME["progress" if song["playing"] else "paused"]
    old = shown.get("bar")
    if not changed("bar", (width, color)):
        return
    if old is None:
        rect(192, 150, 463, 155, THEME["track"])
        old = (0, color)
    done = old[0] if old[1] == color else 0
    if width > done:
        rect(192 + done, 150, 191 + width, 155, color)
    elif width < old[0]:
        rect(192 + width, 150, 191 + old[0], 155, THEME["track"])

def draw_times():
    now = mmss(song["pos"])[:5]
    total = mmss(song["length"])[:5]
    draw_text_block("elapsed", (192, 160, 231, 175), [(192, 160, now, F8x16, THEME["elapsed"])])
    draw_text_block("length", (424, 160, 463, 175), [(464 - 8 * len(total), 160, total, F8x16, THEME["secondary"])])

def bar(x0, y0, x1, y1, color):
    if x1 >= x0:
        rect(x0, y0, x1, y1, color)

def draw_volume_overlay():
    vol = song["vol"]
    if changed("labels", True):
        text(300, 84, "VOLUME", F8x16, THEME["secondary"])
        text(300, 130, "PRESS TO EXIT", F8x16, THEME["secondary"])
    draw_text_block("number", (192, 84, 287, 147), [(192, 84, "--" if vol < 0 else "MAX" if vol == 100 else str(vol), F32x64, THEME["title"])])
    width = 0 if vol < 0 else (164 * vol + 50) // 100
    color = mix(THEME["volume_low"], THEME["volume"], max(0, vol), 100)  # gray to white as it gets louder, green at MAX
    if vol == 100:
        color = THEME["progress"]
    if changed("volbar", (width, color)):
        bar(300, 104, 299 + width, 123, color)
        bar(300 + width, 104, 463, 123, THEME["volume_track"])

def draw_middle():
    """Lyrics, or the volume overlay in the same place."""
    if changed("mode", adjusting):
        paint(192, 84, 463, 147)
        for name in ("lyric", "labels", "number", "volbar"):
            shown.pop(name, None)
    if adjusting:
        draw_volume_overlay()
    else:
        draw_text_block("lyric", (192, 84, 463, 147), lyric_lines())

def columns(x, heights, color):
    """Icon columns, 5 px wide, centered on y 228."""
    for i, h in enumerate(heights):
        rect(x + 5 * i, 228 - h // 2, x + 5 * i + 4, 227 + h // 2, color)

def draw_icon(label, cx, ink):
    """Draws prev, play, pause, next or home at cx. False: not an icon."""
    if label == "prev":
        rect(cx - 12, 216, cx - 9, 239, ink)
        columns(cx - 6, (6, 12, 18, 24), ink)
    elif label == "next":
        columns(cx - 11, (24, 18, 12, 6), ink)
        rect(cx + 9, 216, cx + 12, 239, ink)
    elif label == "play":
        columns(cx - 9, (24, 18, 12, 6), ink)
    elif label == "pause":
        rect(cx - 10, 216, cx - 4, 239, ink)
        rect(cx + 3, 216, cx + 9, 239, ink)
    elif label == "home":
        for i in range(6):  # roof
            rect(cx - 2 - 2 * i, 216 + 2 * i, cx + 1 + 2 * i, 217 + 2 * i, ink)
        rect(cx - 9, 228, cx + 8, 231, ink)
        rect(cx - 9, 232, cx - 4, 239, ink)  # the door stays open between these two
        rect(cx + 3, 232, cx + 8, 239, ink)
    else:
        return False
    return True

def draw_button(index, state):
    """state: (look, label). look is "normal", "selected" or "dim"."""
    if not changed("button%d" % index, state):
        return
    look, label = state
    x = 16 + index * 114
    cx = x + 53
    fill = THEME[{"normal": "button", "selected": "selected", "dim": "dim_button"}[look]]
    ink = THEME[{"normal": "icon", "selected": "selected_icon", "dim": "dim_icon"}[look]]
    rect(x + 3, 200, x + 102, 255, fill)  # two rectangles make the cut corners
    rect(x, 203, x + 105, 252, fill)
    if not draw_icon(label, cx, ink):
        text(x + 17, 216, label, F12x24, ink)

def draw_buttons():
    vol = "VOL --" if song["vol"] < 0 else "VOL%3d" % song["vol"]
    for i, label in enumerate(("prev", "pause" if song["playing"] and not closed else "play", "next", vol)):
        look = "dim" if closed else "selected" if i == selected else "normal"
        draw_button(i, (look, label))

def render():
    """Send only what differs from the screen."""
    if not closed:
        draw_text_block("title", (192, 16, 471, 45), [title_line(song["title"])])
        artist = song["artist"] if len(song["artist"]) <= 27 else song["artist"][:25] + ".."
        draw_text_block("artist", (192, 54, 471, 73), [(192, 54, artist, F10x20, THEME["secondary"])])
        draw_middle()
        draw_progress()
        draw_times()
    draw_buttons()

def repaint():
    """Full screen: only for a new track, or Spotify closing."""
    global stale
    stale = False
    shown.clear()
    draw_background()
    if closed:
        text(104, 88, "Spotify is closed", F16x32, THEME["title"])
        text(135, 132, "Open it on any device", F10x20, THEME["secondary"])
    else:
        shown["mode"] = adjusting  # the middle area is already clear
        if not has_art:
            draw_cover()
    render()

# The other screens: spotify.ps1 plans them, the Pico only draws blocks and buttons.
view, view_bg, view_buttons, view_selected = None, 0, [], 0  # view None: the Spotify screen

def draw_view_button(i):
    x, y, w, h, color, label = view_buttons[i]
    fill, ink = THEME["button"], THEME["icon"]
    if i == view_selected:
        fill, ink = THEME["progress"] if adjusting else THEME["selected"], THEME["selected_icon"]
    if label.startswith("STOP"):  # red, or red text while selected
        if i == view_selected:
            ink = 0xE28A
        else:
            fill, ink = 0xE28A, 0xFFFF
    if label == "VOL":
        label = "VOL --" if song["vol"] < 0 else "VOL%3d" % song["vol"]
    elif label == "PLAY":
        label = "pause" if song["playing"] else "play"
    elif label in ("NEXT", "HOME"):
        label = label.lower()
    if changed("view%d" % i, (fill, label)):
        rect(x, y, x + w - 1, y + h - 1, fill)
        if color:
            rect(x, y, x + 7, y + h - 1, color)
        on, left = len(label), x + (w - 12 * len(label)) // 2
        if adjusting and i == view_selected:  # the volume fills the button from the left
            end = x + w * max(0, song["vol"]) // 100
            if end < x + w:
                rect(end, y, x + w - 1, y + h - 1, THEME["button"])
            on = min(on, max(0, (end - left) // 12))
        if not draw_icon(label, x + w // 2, ink):
            if on:
                text(left, y + h // 2 - 12, label[:on], F12x24, ink)
            if label[on:]:
                text(left + 12 * on, y + h // 2 - 12, label[on:], F12x24, THEME["icon"])

def draw_view_buttons():
    for i in range(len(view_buttons)):
        draw_view_button(i)

def open_view(f):
    """V name background button...: button is "x,y,w,h,color,label"."""
    global view, view_bg, view_buttons, view_selected, adjusting
    buttons = []
    for item in f[3:]:
        b = item.split(",", 5)
        buttons.append((int(b[0]), int(b[1]), int(b[2]), int(b[3]), int(b[4], 16), b[5]))
    if f[1] != view:
        view_selected = 0
    view, view_bg, view_buttons, adjusting = f[1], int(f[2], 16), buttons, False
    view_selected = min(view_selected, max(0, len(buttons) - 1))
    art_chunks.clear()
    shown.clear()
    rect(0, 0, 479, 271, view_bg)
    draw_view_buttons()

# 12 x 12 shapes, drawn twice as large. mark() adds the diagonal line, except on the camera.
MARKS = {
    "mute": ("....####....", "....####....", "....####....", "....####....", "..#.####.#..", "..#.####.#..",
             "..#..##..#..", "...#....#...", "....####....", ".....##.....", ".....##.....", "...######..."),
    "deaf": ("............", "...######...", "..#......#..", ".#........#.", ".#........#.", "#..........#",
             "###......###", "###......###", "###......###", "###......###", "##........##", "............"),
    "cam": ("............", "............", "............", "########...#", "########..##", "########.###",
            "########.###", "########..##", "########...#", "............", "............", "............"),
}

def mark(x, y, name, color):
    for row, line in enumerate(MARKS[name]):
        on = [c == "#" for c in line]
        if name != "cam":
            on = [(on[i] or i + row == 11) and abs(i + row - 11) != 1 for i in range(12)]
        for a, b, lit in runs(on):
            if lit:
                rect(x + 2 * a, y + 2 * row, x + 2 * b - 1, y + 2 * row + 1, color)

def draw_block(f):
    """D name x0,y0,x1,y1 item...: item is "r,x0,y0,x1,y1,color", "t,x,y,font,color,text" or "i,x,y,mark,color,"."""
    if not changed("block " + f[1], f[2:]):
        return
    rect(*[int(v) for v in f[2].split(",")], view_bg)
    for item in f[3:]:
        kind, a, b, c, d, e = item.split(",", 5)
        if kind == "r":
            rect(int(a), int(b), int(c), int(d), int(e, 16))
        elif kind == "i":
            mark(int(a), int(b), c, int(d, 16))
        elif e:
            text(int(a), int(b), e, int(c), int(d, 16))

def power():
    """Long press: screen off or on. The knob and buttons keep working."""
    global off
    if off:
        off = False
        send(BACKLIGHT)
        if view is None:
            repaint()
        print("hello")  # spotify.ps1 sends the cover or the other screen again
    else:
        send(b"\x01", word(0))
        send(b"\x30\x00")
        show()
        off = True

pending, sent_at, turned_at = False, 0, -10  # volume on its way to the PC
toggled_at = -10
heard_at = -60  # last line from spotify.ps1

art_chunks = []  # cover boxes still to draw, as spotify.ps1 planned them

def draw_art():
    """Draw a few boxes of the cover (about 15 ms), then let the knob have a turn."""
    for _ in range(8):
        if not art_chunks:
            return
        rect(*art_chunks[0].pop())
        time.sleep(0.001)  # give the screen time to draw
        if not art_chunks[0]:
            art_chunks.pop(0)
            print("next")  # ready for the next chunk

def handle(line):
    global closed, adjusting, has_art, stale, heard_at, view
    f = line.split("\t")
    heard_at = time.monotonic()
    if f[0] == "V" and len(f) >= 3:
        open_view(f)
    elif f[0] == "D" and len(f) >= 3 and view is not None:
        draw_block(f)
    elif f[0] == "N" and len(f) == 3 and view is not None:  # volume and playing
        if time.monotonic() - turned_at > 1:
            song["vol"] = int(f[1])
        if time.monotonic() - toggled_at > 1.5:
            song["playing"] = f[2] == "1"
        draw_view_buttons()
    elif f[0] == "G" and len(f) == 4:
        if view is not None:
            view, adjusting = None, False
        background[:] = [int(f[1], 16), int(f[2], 16)]
        has_art = f[3] == "1"
        stale = True  # the song line that follows repaints, once
        art_chunks.clear()
    elif f[0] == "X":
        if not closed or view is not None:
            view, closed, adjusting = None, True, False
            art_chunks.clear()
            repaint()
    elif f[0] == "R" and len(f) == 2 and len(f[1]) % 12 == 0 and view is None and not closed:
        todo = []  # 12 hex digits for each box: x0 y0 x1 y1 (in the cover) and color
        for i in range(0, len(f[1]), 12):
            v = int(f[1][i:i + 8], 16)
            todo.append((16 + (v >> 24), 16 + (v >> 16 & 255), 16 + (v >> 8 & 255), 16 + (v & 255), int(f[1][i + 8:i + 12], 16)))
        todo.reverse()
        art_chunks.append(todo)
    elif f[0] == "S" and len(f) == 9 and view is None:
        song["title"], song["artist"] = f[1], f[2]
        if time.monotonic() - toggled_at > 1.5:  # Windows reports play and pause a little late
            song["playing"] = f[3] == "1"
        song["pos"], song["length"] = int(f[4]), int(f[5])
        if time.monotonic() - turned_at > 1:  # do not jump back while the knob turns
            song["vol"] = int(f[6])
        song["lyric"], song["synced"] = f[7], f[8] == "1"
        if closed or stale:
            closed = False
            repaint()
        else:
            render()

# spotify.ps1 sends tab separated lines over the USB serial port.
received = ""
def read_serial():
    """Handle at most one line, so the knob stays responsive."""
    global received
    if "\n" not in received:
        n = supervisor.runtime.serial_bytes_available
        if n:
            received += sys.stdin.read(min(n, 512))
        if "\n" not in received:
            if len(received) > 1400:  # noise without a line end
                received = ""
            return
    line, received = received.split("\n", 1)
    try:
        handle(line)
    except ValueError:  # a line cut off while the Pico started
        pass

repaint()
stale = True  # repaint again with the first song
print("hello")  # spotify.ps1 then sends the cover art again
last = knob.position
moved_at, down_at, down_time, spoiled = -10, None, 0, False
clicked_at = None  # a single press waits here: a second press opens the screen list
DOUBLE = 0.55  # seconds; 0.35 was too short for a normal double press

def turn(step):
    global selected, view_selected, pending, turned_at
    if adjusting:
        if song["vol"] >= 0:
            song["vol"] = max(0, min(100, song["vol"] + 2 * step))
            pending, turned_at = True, time.monotonic()
            if view is None:
                draw_volume_overlay()
    elif view is None:
        selected = max(0, min(3, selected + step))
    elif view_buttons:
        view_selected = max(0, min(len(view_buttons) - 1, view_selected + step))
    if view is None:
        draw_buttons()
    else:
        draw_view_buttons()

def press():
    global adjusting, toggled_at
    if view is not None:
        label = view_buttons[view_selected][5] if view_buttons else ""
        if label == "VOL":
            adjusting = not adjusting
            draw_view_buttons()
        else:
            print("btn %s %s" % (view, label))
            if label == "PLAY":  # show the new icon now, the PC confirms it later
                song["playing"], toggled_at = not song["playing"], time.monotonic()
                draw_view_buttons()
    elif closed:
        return
    elif selected == 3:
        adjusting = not adjusting
        render()
    else:
        if time.monotonic() - heard_at < 15:
            print("cmd " + ("prev", "play", "next")[selected])  # the PC tells Spotify only
        else:
            key((PREV, PLAY, NEXT)[selected])  # no script: a normal media key
        if selected == 1:  # show the new icon now, the PC confirms it later
            song["playing"], toggled_at = not song["playing"], time.monotonic()
            render()

while True:
    show()  # what the last pass drew
    read_serial()
    draw_art()
    position = knob.position
    step = last - position  # this knob counts down when turned clockwise
    last = position
    event = button.events.get()
    if clicked_at is not None and (step or time.monotonic() - clicked_at >= DOUBLE) and down_at is None and not event:
        clicked_at = None
        press()  # before the turn, so it runs the button that was selected
    # Back to the safe first button, so a stray press later cannot pause or cancel a print.
    if view == "PRINTER" and view_selected and clicked_at is None and down_at is None and time.monotonic() - moved_at > 10:
        view_selected = 0
        draw_view_buttons()
    if step:
        moved_at = time.monotonic()
        spoiled = True
        if view is not None or not closed:
            turn(step)
    if pending and time.monotonic() - sent_at >= 0.15:
        print("vol %d" % song["vol"])  # the PC changes Spotify only, not Windows
        pending, sent_at = False, time.monotonic()
    # A push counts on release, and only if the knob stays still: turning it can close the switch by accident.
    if event and event.pressed:
        down_at, spoiled = event.timestamp, time.monotonic() - moved_at < 0.25
        down_time = time.monotonic()
    elif event and down_at is not None:
        held = (event.timestamp - down_at) & 0x1FFFFFFF  # ms, the timestamp wraps
        down_at = None
        if spoiled or held < 30:
            continue
        if clicked_at is not None:
            clicked_at = None
            print("list")
        else:
            clicked_at = time.monotonic()
    elif down_at is not None and not spoiled and time.monotonic() - down_time >= 0.8:
        down_at = clicked_at = None  # the release that follows does nothing
        power()
