#!/usr/bin/env python3
"""Stand-in for `spotread -d`, for testing QuickDensity's window without an i1Pro 3.

Prints spotread's prompts and readings in its format and answers single keys,
as spotread does. Run the app with QUICKDENSITY_SPOTREAD set to this file's path.
With -a it prints ambient light readings, as `spotread -a` does. FAKE_SPOTREAD_NO_DIFFUSER=1
makes the first of those fail as if the diffuser were missing. FAKE_SPOTREAD_LUX=12-18 sets their range.
The app does not pass its environment to spotread, so to use a FAKE_ setting in the window,
point QUICKDENSITY_SPOTREAD at a small shell script that sets it and runs this file.
"""
import os, random, sys, termios, tty

out = sys.stdout
def say(s): out.write(s); out.flush()
def key():
    c = os.read(0, 1).decode(errors="replace")
    return c

fd = 0
if os.isatty(fd):
    tty.setcbreak(fd)
    attrs = termios.tcgetattr(fd); attrs[3] &= ~termios.ECHO; attrs[1] &= ~termios.OPOST; termios.tcsetattr(fd, termios.TCSANOW, attrs)

READ_PROMPT = ("\r\nPlace instrument on spot to be measured,\r\n"
    "and hit [A-Z] to read white and setup FWA compensation (keyed to letter)\r\n"
    "[a-z] to read and make FWA compensated reading from keyed reference\r\n"
    "'r' to set reference, 's' to save spectrum,\r\n"
    "'f' to report cal. refresh rate, 'F' to measure refresh rate\r\n"
    "'h' to toggle high res., 'k' to do a calibration\r\n"
    "Hit ESC or Q to exit, instrument switch or any other key to take a reading: ")

def calibrate(first):
    if first: say("\r\nSpot read needs a calibration before continuing\r\n")
    say("\r\nPlace the instrument on its reflective white reference S/N 0000000,\r\n"
        " and then hit any key to continue,\r\n or hit Esc or Q to abort: ")
    c = key()
    if c in "qQ\x1b": sys.exit(0)
    say("\r\nCalibration complete\r\n")

def reading():
    d = random.choice([0.045, 0.79, 1.82]) + random.uniform(-0.01, 0.01)
    y = 100 * 10 ** -d
    say(f"\r\n\r\n Result is XYZ: {y*0.97:.6f} {y:.6f} {y*0.82:.6f}, D50 Lab: 50.000000 0.400000 0.700000\r\n"
        f"ISO Vis, Type 1, Type 2 Density: {d:.6f} {d+0.03:.6f} {d+0.02:.6f}\r\n")
    for s in "AMTE":
        say(f"Status {s} CMYV Density: {d-0.005:.6f} {d+0.004:.6f} {d+0.02:.6f} {d:.6f}\r\n")

# FAKE_SPOTREAD_REFUSE_FILTER=1 acts like an original i1Pro: any -F (even -F n) is refused,
# and spotread exits with status 255 before calibration, as a tester with an original i1Pro saw on beta 14.
if os.environ.get("FAKE_SPOTREAD_REFUSE_FILTER") and "-F" in sys.argv[1:]:
    say("Setting requested filter not supported by instrument\r\n")
    sys.exit(255)

def light():
    lo, hi = os.environ.get("FAKE_SPOTREAD_LUX", "350-480").split("-")
    y = random.uniform(float(lo), float(hi))
    say(f"\r\n\r\n Result is XYZ: {y*0.983:.6f} {y:.6f} {y*0.823:.6f}, D50 Lab: 168.010061 5.192349 0.198601\r\n"
        f" Ambient = {y:.1f} Lux, CCT = 4823K (Duv 0.0003)\r\n"
        f" Suggested EV @ ISO100 for {y:.1f} Lux incident light = 7.3\r\n"
        " Color Rendering Index (Ra) = 95.9 [ R9 = 98.9 ]\r\n"
        " IES TM-30-15 Rf = 93.92 Rg = 102.87 CCT = 4823 Duv = -0.000722\r\n")

ambient = "-a" in sys.argv[1:]
no_diffuser = bool(os.environ.get("FAKE_SPOTREAD_NO_DIFFUSER"))
calibrate(True)
while True:
    say(READ_PROMPT)
    c = key()
    if c in "qQ\x1b":
        say("q\r\n\r\n\r\nSpot read stopped at user request!\r\nHit Esc or Q to give up, any other key to retry: ")
        if key() in "qQ\x1b": sys.exit(0)
        continue
    if c == "k": calibrate(False); continue
    if ambient and no_diffuser:
        no_diffuser = False
        say("\r\n\r\nSpot read failed due to the sensor being in the wrong position\r\n(Ambient measurement adapter should be fitted)\r\n")
        continue
    light() if ambient else reading()
