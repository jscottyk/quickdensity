# QuickDensity

A small macOS app for quick spot density readings with an X-Rite i1Pro. It is a front end for ArgyllCMS `spotread -d`: calibrate, then read. Readings come from the on-screen Read button or the instrument's own button. Each reading shows ISO Visual or Status T density, absolute or relative to a paper reading, and can be saved to a CSV file.

It does the job of the old QuickRead utility, which turned an i1 into a spot densitometer, without the overhead of a profiling package.

## Status: public beta

QuickDensity is in beta. It has been used for real print work with an i1Pro 3, and tested by a small group of printers before going public. It has also read in M0 with an original (first-generation) i1Pro. It has not yet been tried with an i1Pro 2; reports are welcome.

Check important readings against another instrument or program.

## Requirements

- Apple silicon Mac, macOS 14 Sonoma or later
- ArgyllCMS (tested with 3.5.0), installed separately: Homebrew `brew install argyll-cms`, or the download from [argyllcms.com](https://www.argyllcms.com)
- The instrument must not be held by other software. With X-Rite i1Profiler installed, quit i1Profiler before reading; its device service releases the instrument when it quits.

The app looks for `spotread` in this order: `QUICKDENSITY_SPOTREAD` (a stand-in for testing), a path chosen in Settings, Homebrew (`/opt/homebrew/bin`), MacPorts (`/opt/local/bin`), `/usr/local/bin`, an `Argyll_V*` folder from argyllcms.com in the home folder, `~/Applications`, `/Applications`, `/usr/local` or `/opt` (newest version first), then the login shell's PATH. Downloads, Desktop and Documents are not searched, because listing them makes macOS ask for permission; Choose spotread… covers a copy there. A downloaded Argyll that still carries macOS's quarantine mark is detected, and Allow ArgyllCMS clears it when you click it: on the `Argyll_V*` folder, or on the `spotread` file alone if it is anywhere else.

## Install

Download the zip only from [Releases](../../releases), where GitHub shows its SHA-256 checksum (compare with `shasum -a 256`). Unzip it, and drag `QuickDensity.app` to Applications. The beta is not notarized by Apple, so macOS refuses it the first time: open System Settings > Privacy & Security, click Open Anyway next to QuickDensity, then open it again. `README.txt` in the zip covers installing ArgyllCMS and using the app.

## Build from source

`QuickDensity.swift` is the app; `Spotread.swift` finds and runs `spotread`.

Needs the Xcode Command Line Tools (not the full Xcode).

```sh
./build.sh
cp -R build/QuickDensity.app /Applications/
```

From the repo folder, `build/QuickDensity.app/Contents/MacOS/QuickDensity --selftest` runs the built-in tests (parser, ArgyllCMS search, CSV, Clear and Clear paper). `test/fake-spotread.py` stands in for `spotread` when there is no instrument: `QUICKDENSITY_SPOTREAD="$PWD/test/fake-spotread.py" build/QuickDensity.app/Contents/MacOS/QuickDensity`. `./make-zip.sh` builds the release zip.

spotread sessions are logged to `~/Library/Logs/QuickDensity/`. The newest 20 are kept. Please attach the session log to a bug report; it includes the instrument's serial number (after `S/N`), so delete that first if you don't want it public.

## Reporting problems

Open an issue with the build number (bottom right of the window), the instrument model, the Mac and macOS version, the ArgyllCMS version and how it was installed, what you did, what you saw, a screenshot if it helps, and the session log.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Contributions are accepted under the same license, with a Developer Certificate of Origin sign-off.

## License

Copyright (C) 2026 J. Scott King.

This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. It is distributed WITHOUT ANY WARRANTY; see [LICENSE](LICENSE) for the full text.

ArgyllCMS is by Graeme W. Gill and licensed under the GNU Affero General Public License v3. It is not included with QuickDensity; you install it yourself. QuickDensity runs `spotread` as a separate program and does not include or link any ArgyllCMS code.

QuickDensity is not affiliated with or endorsed by X-Rite. X-Rite, i1Pro and i1Profiler are trademarks of X-Rite, Incorporated.
