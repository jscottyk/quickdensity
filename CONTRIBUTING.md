# Contributing to QuickDensity

Bug reports, readings from instruments the app hasn't been tried with (especially the i1Pro 2), and pull requests are welcome.

## Reporting a problem

Open an issue with:

- the build number (bottom right of the window, e.g. `v0.2.00 Beta (21)`)
- the instrument model, the Mac, and the macOS version
- the ArgyllCMS version and how it was installed (Homebrew or argyllcms.com)
- what you did, what you expected, and what you saw, with a screenshot if it helps
- the session log from `~/Library/Logs/QuickDensity/` (the file whose time matches the problem); it includes the instrument's serial number after `S/N`, so delete that first if you don't want it public

## Pull requests

- Keep a change to one purpose, and say in the description what it fixes or adds and how you tested it.
- Run `./build.sh`, then `build/QuickDensity.app/Contents/MacOS/QuickDensity --selftest`, and make sure it ends with `ALL PASS`. Add a self-test for new behaviour where one can be written without an instrument.
- If the change affects readings, say which instrument you checked it with. `test/fake-spotread.py` covers the app's handling of spotread's output, not the measurements themselves.

## License and sign-off

QuickDensity is licensed under the GNU General Public License, version 3 or (at your option) any later version. By contributing, you agree that your contribution is licensed the same way.

Every commit must be signed off under the [Developer Certificate of Origin](https://developercertificate.org/) (DCO), version 1.1. The sign-off certifies that you wrote the change, or otherwise have the right to submit it under this license. Add it with `git commit -s`, which appends:

```
Signed-off-by: Your Name <your.email@example.com>
```

Use your real name. Pull requests whose commits lack a sign-off can't be merged until they're signed off.
