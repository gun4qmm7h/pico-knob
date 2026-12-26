import supervisor, time, traceback

# Runs pico_knob.py and starts it again after an error, a Ctrl-C or a serial BREAK.
# Without this guard, one stray Ctrl-C over USB leaves the screen blank until the Pico is reset.
try:
    import pico_knob
except KeyboardInterrupt:
    print("interrupted, restarting")
except Exception as e:
    traceback.print_exception(e)
    time.sleep(1)
supervisor.reload()
