QuickDensity 0.2.00 Beta (25)

QuickDensity takes quick spot density readings with an X-Rite i1Pro 2 or i1Pro 3.
Calibrate once, then read with the instrument's button or the Read button. Each reading shows
ISO Visual or Status T density, absolute or relative to the paper, and can be saved to a CSV file.

It has been tested with an i1Pro 3. It should work with an i1Pro 2 but has not been tried with one
yet. If you have one, please report what you see (see below).

An original i1Pro (before the i1Pro 2) may read in M0 only; the one tried so far, with build 16, did.
If you choose M1 or M2 and it cannot, the app says the instrument cannot measure that condition; choose M0 and click Restart.


WHAT YOU NEED

- A Mac with Apple silicon (M1 or later), macOS 14 Sonoma or later.
- ArgyllCMS, which does the measuring. Either way works:

  a) Homebrew (https://brew.sh), then in Terminal:

         brew install argyll-cms

  b) The download from argyllcms.com. Unzip it and leave the Argyll_V... folder in your
     home folder or in Applications, and QuickDensity finds it. If it is somewhere else
     (Downloads, say), click "Choose spotread..." in QuickDensity and pick the file named
     spotread in the bin folder inside the Argyll_V... folder.

     macOS marks the download as coming from the internet and, because Argyll is not
     signed by Apple, will not run it. QuickDensity says so and offers "Allow ArgyllCMS",
     which removes that mark from the Argyll_V... folder and nothing else. Keep the folder
     whole: if spotread has been moved out of it, only the spotread file is changed.

  To check Argyll works, plug in the instrument and run spotread "-?" in Terminal
  (with the Argyll bin folder on your PATH, or the full path to spotread). It lists the
  instrument.

  QuickDensity > Settings shows which spotread it is using.


INSTALL

Download QuickDensity only from https://github.com/jscottyk/quickdensity/releases. The page shows
the zip's SHA-256 checksum; to compare, run  shasum -a 256  followed by the zip's path in Terminal.

1. Unzip and drag QuickDensity.app to Applications.
2. Open it. The beta is not notarized by Apple, so macOS will refuse the first time.
   Go to System Settings > Privacy & Security, scroll down, and click "Open Anyway" next to
   QuickDensity. Then open it again and confirm.


BEFORE YOU START

Only one program can use the instrument at a time. Quit i1Profiler (or any other measuring
software) before opening QuickDensity, and quit QuickDensity before opening i1Profiler.


USING IT

1. Plug in the instrument and open QuickDensity. It takes about 12 seconds to connect.
2. When asked, put the instrument on its white calibration tile and click Calibrate.
3. Click "Read paper" and read a blank area of the paper. Then read your patches: press the
   instrument's button or click Read (Command-R).
4. Show: ISO Visual or Status T (C, M, Y and Visual).
   Paper-relative: subtracts the paper reading from each patch.
   Condition: M0 (no filter), M1 (D50, includes UV) or M2 (UV cut). M1 and M2 need an i1Pro 2 or 3.
   Settings (QuickDensity > Settings): XRGA on or off (on matches current X-Rite software).
   Changing Condition or XRGA reconnects: calibrate again and re-read the paper.
5. After each reading the cursor is in that reading's Label field: type a name if you want one.
   Click in any other row's Label field to name or rename it.
   Drag a column edge to resize it. QuickDensity keeps the widths, separately for ISO Visual
   and Status T.
6. Save: New CSV... starts a file and keeps saving each reading to it. Add to CSV... adds to
   an earlier QuickDensity file.
7. Clear readings: ends the current set, for example when you move on to the next print. Numbering
   starts again at 1, saving to the current file stops, and the next New CSV... holds only
   the readings taken after the clear. If some readings are not saved, QuickDensity asks
   first. The paper reading is kept; read the paper again if the next print is on a
   different paper.
8. Clear paper: drops the paper reading without clearing the table. Readings already taken
   keep their paper-relative values; readings after it are absolute until you click
   "Read paper" again.

A reading above 3.0 is marked with a warning. That usually means the instrument was not on
the paper when it read.

If the instrument stops answering over USB, QuickDensity stops and says so. Your readings are
kept. Click Restart first; if that doesn't work, unplug and replug the instrument, then click
Restart. Please report whether Restart alone worked.


FEEDBACK AND LICENSE

To report a problem, open an issue at https://github.com/jscottyk/quickdensity/issues with the
build number (bottom right of the window), the instrument model, your Mac and macOS version,
the ArgyllCMS version and how you installed it, what you did and what you saw, a screenshot,
and the latest log file from:

    ~/Library/Logs/QuickDensity/

(In Finder: Go > Go to Folder..., then paste that path.) The log includes your instrument's
serial number, and issues on GitHub are public: delete the number after "S/N" first if you
don't want to share it. QuickDensity keeps the newest 20 logs.

QuickDensity is free software under the GNU GPL, version 3 or later: see NOTICE.txt and
LICENSE.txt. Source code and releases: https://github.com/jscottyk/quickdensity
