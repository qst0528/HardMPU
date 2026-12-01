#!/usr/bin/env python3
"""mpuloop.py - MIDI side of MPUTEST.COM.

Wire the MPU's MIDI OUT to this PC's MIDI IN and this PC's MIDI OUT to the
MPU's MIDI IN. Run this first, then MPUTEST on the PC-98.

MPUTEST sends a marker F0 7D 01 nn F7 at the start of test nn. This script
then sends the MIDI IN data for that test (STIM[nn], starting 200 ms after
the marker) and logs everything that comes from the MPU's MIDI OUT.

    python3 mpuloop.py [/dev/snd/midiCxDy] [log file]

Stop with Ctrl-C after MPUTEST ends.
"""
import os, select, sys, time

DEV = sys.argv[1] if len(sys.argv) > 1 else "/dev/snd/midiC4D0"
LOG = sys.argv[2] if len(sys.argv) > 2 else "mpuloop.log"
START_MS = 200


def h(s):
    return bytes.fromhex(s)


# MIDI IN data per test: list of (ms after start, bytes)
NOTES = [(0, h("90 3C 40")), (100, h("90 40 40")), (300, h("80 3C 40")),
         (400, h("90 40 00"))]
STIM = {
    10: [(0, h("90 3C 40")), (100, h("3E 40")),         # running status
         (200, h("FE")),                                 # active sensing
         (300, h("3C 00")),
         (400, h("90 40 F8 40")),                        # clock inside a message
         (500, h("40 00")),
         (600, h("91 3C 40 3C 00"))],
    11: [(0, h("E0 00 50")), (100, h("B0 01 40")), (200, h("B0 07 64")),
         (300, h("B0 40 7F")), (400, h("B0 40 00")), (500, h("B0 60 01")),
         (600, h("D0 40")), (700, h("A0 3C 20")), (800, h("C0 05"))],
    13: [(0, h("90 3C 40")), (100, h("91 3E 40")), (300, h("80 3C 40")),
         (400, h("81 3E 40"))],
    16: [(0, h("90 3C 40")), (100, h("90 40 40")), (200, h("B0 7B 00")),
         (400, h("B0 7B 00")), (500, h("91 43 40")), (600, h("B1 7B 00"))],
    17: [(0, h("B0 7C 00")), (100, h("B0 7E 01")), (200, h("B0 7A 00")),
         (300, h("B0 79 00")), (400, h("B0 78 00"))],
    19: [(0, h("F0 41 10 42 12 40 00 7F 00 41 F7")), (300, h("90 3C 40")),
         (400, h("80 3C 40"))],
    20: [(0, h("F0 41 10 42 12 40 00 7F 00 41 F7")),
         (300, h("F0 01 02 03 90 3C 40")),               # ended by a status
         (400, h("80 3C 40"))],
    22: NOTES + [(600, h("C1 05")), (700, h("E0 00 50"))],
    24: [(0, h("90 3C 40")), (200, h("FA")), (400, h("90 40 40")),
         (600, h("80 40 40")), (800, h("FC")), (1000, h("90 43 40"))],
    26: [(0, h("C1 05")), (100, h("C2 07")), (200, h("C1 06"))],
    28: [(0, h("F2 10 20")), (100, h("F3 05")), (200, h("F6")),
         (300, h("90 3C 40"))],
    30: [(0, h("90 3C 40")), (100, h("FE")), (200, h("F0 01 02 F7")),
         (300, h("3E 40"))],
}
STIM[12] = STIM[11]
STIM[14] = STIM[13]
STIM[15] = STIM[13]
STIM[18] = STIM[17]
STIM[21] = STIM[19]
STIM[23] = STIM[22]
STIM[25] = STIM[24]
STIM[27] = STIM[26]


def main():
    fd = os.open(DEV, os.O_RDWR | os.O_NONBLOCK)
    log = open(LOG, "w")
    t0 = time.monotonic()
    pending = []        # (time, bytes)
    line = []           # bytes from MPU MIDI OUT, not yet written
    line_t = None
    f8 = 0              # MIDI clocks, counted instead of listed
    sysex = None

    def now_ms():
        return (time.monotonic() - t0) * 1000

    def flush():
        nonlocal line, line_t, f8
        if line or f8:
            s = " ".join("%02X" % b for b in line)
            if f8:
                s += "  (F8 x%d)" % f8
            log.write("%9.1f out %s\n" % (line_t if line_t is not None else now_ms(), s))
            log.flush()
        line, line_t, f8 = [], None, 0

    print("listening on", DEV, "log", LOG)
    try:
        while True:
            t = now_ms()
            # send due MIDI IN data
            due = [p for p in pending if p[0] <= t]
            for p in due:
                pending.remove(p)
                os.write(fd, p[1])
                flush()
                log.write("%9.1f in  %s\n" % (t, p[1].hex(" ").upper()))
                log.flush()
            timeout = 0.05
            if pending:
                timeout = max(0, min(timeout, (min(p[0] for p in pending) - t) / 1000))
            r, _, _ = select.select([fd], [], [], timeout)
            if not r:
                if line and now_ms() - line_t > 30:
                    flush()
                continue
            for b in os.read(fd, 256):
                if b == 0xF8:
                    f8 += 1
                    if line_t is None:
                        line_t = now_ms()
                    continue
                if sysex is not None:
                    sysex.append(b)
                    if b == 0xF7:
                        if len(sysex) == 5 and sysex[1:3] == [0x7D, 0x01]:
                            n = sysex[3]
                            flush()
                            msg = "--- test %d (marker) ---" % n
                            print(msg)
                            log.write("%9.1f %s\n" % (now_ms(), msg))
                            base = now_ms() + START_MS
                            for ms, data in STIM.get(n, []):
                                pending.append((base + ms, data))
                        else:
                            if line_t is None:
                                line_t = now_ms()
                            line.extend(sysex)
                        sysex = None
                    continue
                if b == 0xF0:
                    sysex = [b]
                    continue
                if line_t is None:
                    line_t = now_ms()
                line.append(b)
    except KeyboardInterrupt:
        pass
    flush()
    log.close()
    os.close(fd)


if __name__ == "__main__":
    main()
