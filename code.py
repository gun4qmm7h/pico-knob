import board, busio, digitalio, supervisor, sys, time, usb_hid

# Ender 3 V2 DWIN screen on UART0, knob on GP2/GP3/GP4, buzzer GP5.
uart = busio.UART(board.GP0, board.GP1, baudrate=115200, timeout=0)

def pin(p):
    d = digitalio.DigitalInOut(p)
    d.switch_to_input(pull=digitalio.Pull.UP)
    return d
A, B, ENT = pin(board.GP2), pin(board.GP3), pin(board.GP4)
beep = digitalio.DigitalInOut(board.GP5)
beep.switch_to_output(False)

cc = next(d for d in usb_hid.devices if d.usage_page == 0x0C and d.usage == 0x01)
VOL_UP, VOL_DOWN, PLAY = 0xE9, 0xEA, 0xCD

def key(code):
    cc.send_report(bytes([code, 0]))
    cc.send_report(bytes([0, 0]))

TAIL = b"\xCC\x33\xC3\x3C"
def word(v): return bytes((v >> 8, v & 255))
def clear(): uart.write(b"\xAA\x01\x00\x00" + TAIL)
def text(x, y, s, size=5, fg=0xFFFF, bg=0x0000):
    uart.write(b"\xAA\x11" + bytes((0x40 | size,)) + word(fg) + word(bg) + word(x) + word(y) + s.encode() + TAIL)

uart.write(b"\xAA\x00" + TAIL)
time.sleep(0.3)
clear()
text(20, 20, "Pico 2 W", 6)
text(20, 100, "Knob: volume", 4)
text(20, 140, "Press: play/pause", 4)
beep.value = True; time.sleep(0.05); beep.value = False
print("ready")

def show(msg):
    text(20, 200, msg + " " * (14 - len(msg)), 6)
    print(msg)

# spotify.ps1 sends "title<TAB>artist" lines over the USB serial port.
line, song = "", None
def read_song():
    global line, song
    while supervisor.runtime.serial_bytes_available:
        c = sys.stdin.read(1)
        if c != "\n":
            line = (line + c)[:80]
            continue
        if line != song:
            song = line
            title, _, artist = line.partition("\t")
            text(10, 260, "%-18.18s" % title, 4)
            text(10, 300, "%-21.21s" % artist, 3, fg=0x07E0)
        line = ""

lastA = A.value
while True:
    read_song()
    a = A.value
    if a != lastA:
        lastA = a
        if not a:
            if B.value:
                key(VOL_UP); show("Vol +")
            else:
                key(VOL_DOWN); show("Vol -")
    if not ENT.value:
        key(PLAY); show("Play/Pause")
        while not ENT.value: time.sleep(0.01)
        time.sleep(0.05)
