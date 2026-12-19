// QuickDensity — quick spot density readings with an X-Rite i1Pro 3.
// A front end for ArgyllCMS `spotread -d`: runs spotread in a pseudo-terminal,
// sends it keystrokes, and parses its density output.
//
// Run `QuickDensity --selftest` to check the parser against a recorded spotread transcript.
import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Finding spotread

/// Where ArgyllCMS's spotread is. Homebrew is the documented install, but testers may have
/// MacPorts or the download from argyllcms.com unpacked somewhere in their home folder.
/// Order: QUICKDENSITY_SPOTREAD (a stand-in for testing), the path the user chose, Homebrew,
/// MacPorts, /usr/local, unpacked Argyll_V* folders (newest version first), then the login shell's PATH.
enum SpotreadLocator {
    static let defaultsKey = "spotreadPath"
    static let fixed = ["/opt/homebrew/bin/spotread", "/opt/local/bin/spotread", "/usr/local/bin/spotread"]

    /// Folders searched for an unpacked Argyll_V* folder. Downloads, Desktop and Documents are
    /// left out on purpose: listing them makes macOS ask the user for permission. A copy there is
    /// found with Choose spotread… (a file picked in an Open panel needs no permission prompt).
    static func searchRoots(home: String) -> [String] {
        [home, home + "/Applications", "/Applications", "/usr/local", "/opt"]
    }

    /// "Argyll_V3.4.1" -> [3, 4, 1]; nil for anything else.
    static func argyllVersion(_ name: String) -> [Int]? {
        guard name.hasPrefix("Argyll_V") else { return nil }
        let parts = name.dropFirst("Argyll_V".count).split(separator: ".").map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.compactMap { $0 }
    }

    /// spotread paths inside Argyll_V* folders under the search roots, newest version first.
    static func unpacked(home: String, list: (String) -> [String]) -> [String] {
        var found: [([Int], String)] = []
        for root in searchRoots(home: home) {
            for name in list(root) {
                if let v = argyllVersion(name) { found.append((v, root + "/" + name + "/bin/spotread")) }
            }
        }
        return found.sorted { $1.0.lexicographicallyPrecedes($0.0) }.map { $0.1 }
    }

    static func find(env: String?, saved: String?, home: String,
                     isExecutable: (String) -> Bool, list: (String) -> [String],
                     shellLookup: () -> String?) -> String? {
        if let env { return env }
        if let saved, isExecutable(saved) { return saved }
        for c in fixed where isExecutable(c) { return c }           // stop before listing any folder
        for c in unpacked(home: home, list: list) where isExecutable(c) { return c }
        if let s = shellLookup(), isExecutable(s) { return s }
        return nil
    }

    /// The real lookup on this Mac.
    static func locate() -> String? {
        let fm = FileManager.default
        return find(env: ProcessInfo.processInfo.environment["QUICKDENSITY_SPOTREAD"],
                    saved: UserDefaults.standard.string(forKey: defaultsKey),
                    home: NSHomeDirectory(),
                    isExecutable: { fm.isExecutableFile(atPath: $0) },
                    list: { (try? fm.contentsOfDirectory(atPath: $0)) ?? [] },
                    shellLookup: loginShellLookup)
    }

    /// `command -v spotread` in the user's login shell, for an Argyll bin folder added to PATH
    /// in .zprofile or .zshrc as Argyll's install notes suggest. Gives up after 3 seconds.
    static func loginShellLookup() -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-l", "-i", "-c", "command -v spotread"]
        let out = Pipe()
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(3)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate(); return nil }
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.last { $0.hasPrefix("/") }
    }

    /// True if macOS marked the file as downloaded from the internet. The argyllcms.com
    /// binaries are not signed by Apple, so macOS refuses to run them while this mark is set.
    static func isQuarantined(_ path: String) -> Bool {
        getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) >= 0
    }

    /// The folder to clear: the Argyll_V* folder if spotread is in one, otherwise spotread's own folder.
    static func quarantineRoot(_ path: String) -> String {
        let bin = (path as NSString).deletingLastPathComponent
        let parent = (bin as NSString).deletingLastPathComponent
        return argyllVersion((parent as NSString).lastPathComponent) != nil ? parent : bin
    }
}

// MARK: - Parser (pure, no UI; exercised by --selftest)

enum PromptKind: Equatable { case calibrate, read, retry }
enum ParserEvent: Equatable { case line(String), prompt(PromptKind) }

/// Splits spotread's pty output into lines and prompts.
/// Output arrives with \r\n line ends, and prompts end in ": " with no newline.
struct LineSplitter {
    private var buffer = String.UnicodeScalarView()

    mutating func feed(_ text: String) -> [ParserEvent] {
        buffer.append(contentsOf: text.unicodeScalars)
        var out: [ParserEvent] = []
        // Split on unicode scalars: in Swift, "\r\n" is one Character, so a Character search misses it.
        while let r = buffer.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
            let line = String(String.UnicodeScalarView(buffer[..<r])).trimmingCharacters(in: .whitespaces)
            buffer.removeSubrange(...r)
            // A prompt that arrived in the same chunk as the text after it ends up inside a full line.
            if let k = LineSplitter.promptKind(line) { out.append(.prompt(k)) }
            else if !line.isEmpty { out.append(.line(line)) }
        }
        if let k = LineSplitter.promptKind(String(buffer).trimmingCharacters(in: .whitespaces)) {
            out.append(.prompt(k)); buffer = String.UnicodeScalarView()
        }
        return out
    }

    static func promptKind(_ line: String) -> PromptKind? {
        // The prompt may be followed by the echo of the key that answered it (e.g. "...take a reading: q").
        guard let colon = line.lastIndex(of: ":"),
              line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces).count <= 1 else { return nil }
        let t = String(line[...colon])
        if t.contains("take a reading") { return .read }
        if t.contains("Q to abort") { return .calibrate }
        if t.contains("retry") { return .retry }
        return nil
    }

    /// Whatever is left that is not a full line (used when the process ends).
    mutating func remainder() -> String? {
        let t = String(buffer).trimmingCharacters(in: .whitespacesAndNewlines)
        buffer = String.UnicodeScalarView()
        return t.isEmpty ? nil : t
    }
}

/// Recognises spotread messages the app must act on beyond prompts.
enum SpotreadNotice {
    /// spotread prints this when the instrument stops answering on USB. It then repeats it without end.
    /// spotread prints this, then its whole usage text, when no instrument is plugged in.
    static func isNoInstrument(_ line: String) -> Bool {
        line.contains("no instrument detected")
    }
    static let noInstrumentMessage = "No instrument found. Plug in the i1Pro, then click Restart."

    /// spotread prints this, then exits (status 255), when the instrument refuses the -F filter setting.
    static func isFilterUnsupported(_ line: String) -> Bool {
        line.contains("filter not supported by instrument")
    }
    static func filterUnsupportedMessage(_ condition: Condition) -> String {
        "This i1Pro cannot measure \(condition.rawValue) (spotread: setting requested filter not supported by instrument). Choose M0 under Condition. Your readings are kept."
    }

    static func isUSBError(_ line: String) -> Bool {
        line.contains("icoms_usb_transaction") || line.contains("ReadPipeAsync failed")
    }

    /// The message to show for "Calibration failed with '<reason>' (...)", or nil for any other line.
    static func calibrationFailure(_ line: String) -> String? {
        guard let start = line.range(of: "Calibration failed with '") else { return nil }
        let rest = line[start.upperBound...]
        let reason = rest.firstIndex(of: "'").map { String(rest[..<$0]) } ?? String(rest)
        if reason.localizedCaseInsensitiveContains("sensor position") {
            return "Calibration failed: the i1Pro 3 is not seated on its white tile (spotread: \(reason)). Seat it fully on the tile, then click Calibrate."
        }
        return "Calibration failed (spotread: \(reason)). Put the i1Pro 3 on its white tile, then click Calibrate."
    }
}

struct Densities: Equatable {
    var isoVisual = 0.0, type1 = 0.0, type2 = 0.0
    var statusA: [Double] = [], statusM: [Double] = [], statusT: [Double] = [], statusE: [Double] = []  // C M Y V
}

struct ParsedReading: Equatable {
    var xyz: [Double] = []
    var lab: [Double] = []
    var d = Densities()
    var hasISO = false
}

enum AssembledReading: Equatable {
    case complete(ParsedReading)
    case rejected(String)
}

/// Collects the result lines of one reading. A reading is judged complete only at the next
/// reading prompt, the point at which spotread has finished printing it.
struct ReadingAssembler {
    private var partial: ParsedReading?

    static func numbers(after marker: String, in line: String) -> [Double] {
        guard let r = line.range(of: marker) else { return [] }
        return line[r.upperBound...].split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
    }

    mutating func take(line: String) {
        let n = ReadingAssembler.numbers
        if line.hasPrefix("Result is XYZ:") {
            var p = ParsedReading()
            p.xyz = Array(n("XYZ:", line).prefix(3))
            p.lab = Array(n("Lab:", line).prefix(3))
            partial = p
        } else if partial != nil {
            if line.hasPrefix("ISO Vis") {
                let v = n("Density:", line)
                if v.count == 3 { partial!.d.isoVisual = v[0]; partial!.d.type1 = v[1]; partial!.d.type2 = v[2]; partial!.hasISO = true }
            } else if line.hasPrefix("Status A CMYV") { partial!.d.statusA = n("Density:", line) }
            else if line.hasPrefix("Status M CMYV") { partial!.d.statusM = n("Density:", line) }
            else if line.hasPrefix("Status T CMYV") { partial!.d.statusT = n("Density:", line) }
            else if line.hasPrefix("Status E CMYV") { partial!.d.statusE = n("Density:", line) }
        }
    }

    mutating func reset() { partial = nil }

    /// Call at the reading prompt. nil = no reading was in progress.
    mutating func flush() -> AssembledReading? {
        guard let p = partial else { return nil }
        partial = nil
        var missing: [String] = []
        if p.xyz.count != 3 { missing.append("XYZ") }
        if p.lab.count != 3 { missing.append("Lab") }
        if !p.hasISO { missing.append("ISO Visual") }
        for (name, s) in [("Status A", p.d.statusA), ("Status M", p.d.statusM), ("Status T", p.d.statusT), ("Status E", p.d.statusE)]
            where s.count != 4 { missing.append(name) }
        let all = p.xyz + p.lab + [p.d.isoVisual, p.d.type1, p.d.type2] + p.d.statusA + p.d.statusM + p.d.statusT + p.d.statusE
        if !all.allSatisfy({ $0.isFinite }) { missing.append("finite values") }
        return missing.isEmpty ? .complete(p) : .rejected("missing " + missing.joined(separator: ", "))
    }
}

// MARK: - Self-test

enum SelfTest {
    static let transcript = [
        "\r\nSpot read needs a calibration before continuing\r\n\r\n",
        "Place the instrument on its reflective white reference S/N 2011953,\r\n and then hit any key to continue,\r\n or hit Esc or Q to abort: ",
        " \r\nCalibration complete\r\n\r\n",
        "Place instrument on spot to be measured,\r\nand hit [A-Z] to read white and setup FWA compensation (keyed to letter)\r\n",
        "[a-z] to read and make FWA compensated reading from keyed reference\r\n'r' to set reference, 's' to save spectrum,\r\n",
        "'f' to report cal. refresh rate, 'F' to measure refresh rate\r\n'h' to toggle high res., 'k' to do a calibration\r\n",
        "Hit ESC or Q to exit, instrument switch or any other key to take a reading: ",
        " \r\n\r\n Result is XYZ: 86.085174 89.314177 71.010164, D50 Lab: 95.711561 -0.059299 2.351415\r\n",
        "ISO Vis, Type 1, Type 2 Density: 0.048146 0.097331 0.083657\r\n",
        "Status A CMYV Density: 0.044953 0.050498 0.069139 0.048146\r\n",
        "Status M CMYV Density: 0.044742 0.049886 0.066231 0.048146\r\n",
        "Status T CMYV Density: 0.045432 0.050973 0.064718 0.048146\r\n",
        "Status E CMYV Density: 0.045432 0.050973 0.070645 0.048146\r\n\r\n",
        "Place instrument on spot to be measured,\r\n'h' to toggle high res., 'k' to do a calibration\r\n",
        "Hit ESC or Q to exit, instrument switch or any other key to take a reading: ",
        "q\r\n\r\n\r\nSpot read stopped at user request!\r\nHit Esc or Q to give up, any other key to retry: ",
    ].joined()

    static func run() -> Int32 {
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            print((ok ? "PASS " : "FAIL ") + what)
            if !ok { failures += 1 }
        }

        // Finding spotread (build 14).
        let home = "/Users/t"
        check(SpotreadLocator.argyllVersion("Argyll_V3.4.1") == [3, 4, 1], "Argyll folder version parsed")
        check(SpotreadLocator.argyllVersion("Argyll_V3.x") == nil && SpotreadLocator.argyllVersion("Argyll") == nil, "non-version folders ignored")
        let dirs: [String: [String]] = [home: ["Argyll_V2.3.1", "Argyll_V3.10.0", "Argyll_V3.4.1", "Music"], "/Applications": ["Argyll_V3.5.0"],
                                        home + "/Downloads": ["Argyll_V9.0.0"]]
        check(!SpotreadLocator.searchRoots(home: home).contains { $0.hasSuffix("/Downloads") || $0.hasSuffix("/Desktop") || $0.hasSuffix("/Documents") },
              "Downloads, Desktop, Documents never listed (privacy prompt)")
        var listed: [String] = []
        _ = SpotreadLocator.find(env: nil, saved: nil, home: home, isExecutable: { $0 == "/opt/homebrew/bin/spotread" },
                                 list: { listed.append($0); return [] }, shellLookup: { nil })
        check(listed.isEmpty, "no folder listed when Homebrew's spotread is there")
        let un = SpotreadLocator.unpacked(home: home, list: { dirs[$0] ?? [] })
        check(un.first == home + "/Argyll_V3.10.0/bin/spotread" && un.last == home + "/Argyll_V2.3.1/bin/spotread", "newest Argyll folder first (3.10 > 3.5 > 3.4)")
        let have: Set<String> = [home + "/Argyll_V3.4.1/bin/spotread", "/Users/t/x/spotread"]
        func find(env: String? = nil, saved: String? = nil, shell: String? = nil, extra: Set<String> = []) -> String? {
            SpotreadLocator.find(env: env, saved: saved, home: home, isExecutable: { have.union(extra).contains($0) },
                                 list: { dirs[$0] ?? [] }, shellLookup: { shell })
        }
        check(find() == home + "/Argyll_V3.4.1/bin/spotread", "argyllcms.com download found in home folder")
        check(find(extra: ["/opt/homebrew/bin/spotread"]) == "/opt/homebrew/bin/spotread", "Homebrew preferred over a download")
        check(find(saved: "/Users/t/x/spotread", extra: ["/opt/homebrew/bin/spotread"]) == "/Users/t/x/spotread", "chosen path preferred")
        check(find(saved: "/gone/spotread") == home + "/Argyll_V3.4.1/bin/spotread", "missing chosen path falls back to search")
        check(find(env: "/fake") == "/fake", "QUICKDENSITY_SPOTREAD wins")
        check(SpotreadLocator.find(env: nil, saved: nil, home: home, isExecutable: { $0 == "/p/spotread" }, list: { _ in [] }, shellLookup: { "/p/spotread" }) == "/p/spotread", "login shell PATH used last")
        check(SpotreadLocator.find(env: nil, saved: nil, home: home, isExecutable: { _ in false }, list: { _ in [] }, shellLookup: { nil }) == nil, "nothing found")
        check(SpotreadLocator.quarantineRoot("/Users/t/Argyll_V3.4.1/bin/spotread") == "/Users/t/Argyll_V3.4.1", "quarantine cleared on the Argyll folder")
        check(SpotreadLocator.quarantineRoot("/Users/t/tools/spotread") == "/Users/t/tools", "quarantine cleared on spotread's folder otherwise")

        // Suspect readings and the CSV upgrade for files from builds 3–9.
        check(Reading.isSuspect(3.661432) && !Reading.isSuspect(1.817381) && !Reading.isSuspect(3.0), "suspect threshold: above 3.0 only")
        check(DensityModel.csvHeader.hasSuffix(",suspect"), "CSV ends with suspect column")
        let old = DensityModel.headerBeforeSuspect + "\nS,1,\"a, b\",t\nS,2,,t\n"
        let up = DensityModel.upgradedToSuspect(old)
        check(DensityModel.headerLine(up) == DensityModel.csvHeader, "old CSV header upgraded")
        check(up == DensityModel.csvHeader + "\nS,1,\"a, b\",t,\nS,2,,t,\n", "old CSV rows get an empty suspect value")

        // Messages spotread prints that are not prompts.
        let wrongPos = "Calibration failed with 'Wrong Sensor Position' (Standard adapter should be fitted and instrument placed on calibration tile)"
        check(SpotreadNotice.calibrationFailure(wrongPos)?.contains("not seated on its white tile") == true, "calibration failure: wrong sensor position")
        check(SpotreadNotice.calibrationFailure("Calibration failed with 'Lamp failure' (x)")?.contains("Lamp failure") == true, "calibration failure: other reason")
        check(SpotreadNotice.calibrationFailure("Calibration complete") == nil, "calibration failure: not on success")
        check(LineSplitter.promptKind("Hit any key to retry, or Esc or Q to abort:") == .calibrate, "calibration retry prompt is a calibrate prompt")
        check(SpotreadNotice.isUSBError("icoms_usb_transaction: ReadPipeAsync failed with 0xe00002c0"), "USB error line")
        check(!SpotreadNotice.isUSBError("Calibration complete"), "USB error: not on normal lines")
        check(SpotreadNotice.isNoInstrument("Diagnostic: Unknown, inappropriate or no instrument detected"), "no-instrument line (spotread 3.5.0)")
        check(!SpotreadNotice.isNoInstrument("Calibration complete"), "no-instrument: not on normal lines")
        check(SpotreadNotice.isFilterUnsupported("Setting requested filter not supported by instrument"), "filter-unsupported line (spotread 3.5.0)")
        check(!SpotreadNotice.isFilterUnsupported("Calibration complete"), "filter-unsupported: not on normal lines")
        check(SpotreadNotice.filterUnsupportedMessage(.m2).contains("cannot measure M2"), "filter-unsupported message names the condition")
        check(!Condition.m0.spotreadArguments(xrga: true).contains("-F"), "M0 sends no -F (original i1Pro refuses it)")
        check(Condition.m0.spotreadArguments(xrga: false) == ["-d", "-A", "N"], "M0 arguments")
        check(Condition.m2.spotreadArguments(xrga: true) == ["-d", "-A", "X", "-F", "u"], "M2 arguments keep -F u")
        check(Condition.m1.spotreadArguments(xrga: true).suffix(2) == ["-F", "5"], "M1 arguments keep -F 5")
        let changed = DensityModel.settingsChangedMessage
        check(DensityModel.messageAfterCalibration(changed, paperRelative: true, hasPaper: false) == DensityModel.rereadPaperMessage, "after calibration: settings-changed becomes re-read paper")
        check(DensityModel.messageAfterCalibration(changed, paperRelative: false, hasPaper: false) == "", "after calibration: settings-changed clears when not paper-relative")
        check(DensityModel.messageAfterCalibration(changed, paperRelative: true, hasPaper: true) == "", "after calibration: settings-changed clears when paper is read")
        check(DensityModel.messageAfterCalibration("Calibration failed. x", paperRelative: true, hasPaper: false) == "", "after calibration: calibration message clears")
        check(DensityModel.messageAfterCalibration("Could not write the CSV file", paperRelative: true, hasPaper: false) == "Could not write the CSV file", "after calibration: other messages kept")

        // Feed the transcript in awkward chunk sizes, including ones that split \r from \n.
        for chunk in [1, 2, 7, 64, 100_000] {
            var split = LineSplitter(), asm = ReadingAssembler()
            var prompts: [PromptKind] = [], readings: [AssembledReading] = [], lines: [String] = []
            let scalars = Array(transcript.unicodeScalars)
            var i = 0
            while i < scalars.count {
                var s = String.UnicodeScalarView(); s.append(contentsOf: scalars[i..<min(i + chunk, scalars.count)])
                for e in split.feed(String(s)) {
                    switch e {
                    case .line(let l): lines.append(l); asm.take(line: l)
                    case .prompt(let k):
                        prompts.append(k)
                        if k == .read, let r = asm.flush() { readings.append(r) }
                    }
                }
                i += chunk
            }
            check(prompts == [.calibrate, .read, .read, .retry], "chunk \(chunk): prompts \(prompts)")
            check(lines.contains("Calibration complete"), "chunk \(chunk): calibration line")
            check(readings.count == 1, "chunk \(chunk): one reading (\(readings.count))")
            if case .complete(let p)? = readings.first {
                check(p.xyz == [86.085174, 89.314177, 71.010164], "chunk \(chunk): XYZ")
                check(p.lab == [95.711561, -0.059299, 2.351415], "chunk \(chunk): Lab")
                check(p.d.isoVisual == 0.048146 && p.d.type1 == 0.097331 && p.d.type2 == 0.083657, "chunk \(chunk): ISO Visual, Type 1/2")
                check(p.d.statusT == [0.045432, 0.050973, 0.064718, 0.048146], "chunk \(chunk): Status T")
                check(p.d.statusE == [0.045432, 0.050973, 0.070645, 0.048146], "chunk \(chunk): Status E")
            } else { check(false, "chunk \(chunk): reading complete") }
        }

        // An incomplete reading is rejected, not stored with zeros.
        var asm = ReadingAssembler()
        asm.take(line: "Result is XYZ: 1 2 3, D50 Lab: 4 5 6")
        asm.take(line: "Status T CMYV Density: 0.1 0.2 0.3 0.4")
        if case .rejected? = asm.flush() { check(true, "incomplete reading rejected") } else { check(false, "incomplete reading rejected") }
        check(asm.flush() == nil, "nothing pending after flush")

        // Formatting.
        check(fmt(-0.0003, 3) == "0.000", "negative zero shown as 0.000")
        check(fmt(0.82149, 3) == "0.821", "three decimals")
        check(csvField("=1+1") == "\"'=1+1\"", "CSV formula guard")
        check(csvField("a \"b\"") == "\"a \"\"b\"\"\"", "CSV quote escaping")
        check(csvField("\t=1") == "\"'\t=1\"", "CSV formula guard, leading tab")
        check(csvNumber(0.05080 - 0.05083) == "0.0000", "CSV negative zero shown as 0.0000")
        check(csvNumber(-0.0123) == "-0.0123", "CSV negative value kept")
        let excel = "\u{FEFF}" + DensityModel.csvHeader + "\r\n1,2\r\n"
        let norm = DensityModel.normalizedCSV(excel)
        check(DensityModel.headerLine(norm) == DensityModel.csvHeader, "Excel CSV (BOM, CRLF) header recognised")
        check(!norm.contains("\r") && norm.hasSuffix("\n"), "Excel CSV line ends normalised")
        check(DensityModel.csvHeader.hasPrefix("session,number,"), "CSV has session column")
        let file = "h\nS1,1,a\nS2,1,b\nS2,2,c\n"
        check(DensityModel.prefix(keeping: file, droppingSession: "S2") == "h\nS1,1,a\n", "Add drops this session's earlier rows")
        check(DensityModel.prefix(keeping: "h\nS1,1,a", droppingSession: "S2") == "h\nS1,1,a\n", "Add keeps other sessions, ends with newline")

        // Clear starts a new set (build 19).
        let m = DensityModel()
        func reading(_ n: Int) -> Reading {
            Reading(number: n, label: "", time: Date(), lab: [50, 0, 0], xyz: [18, 18, 18], d: Densities(isoVisual: 1.2), paper: nil,
                    isPaper: false, xrga: true, condition: .m0, calibratedAt: nil)
        }
        m.readings = [reading(1), reading(2), reading(3)]
        check(m.nextNumber == 4, "numbering continues before a clear")
        m.paper = PaperRef(number: 1, d: Densities(isoVisual: 0.08), time: Date())
        let idBefore = m.sessionID
        m.startNewSet(at: Date(timeIntervalSinceNow: 61))
        check(m.readings.isEmpty && m.nextNumber == 1, "after Clear, numbering starts again at 1")
        check(m.csvURL == nil && m.unsavedCount == 0, "after Clear, no file is being saved to and nothing is unsaved")
        check(m.sessionID != idBefore, "after Clear, a new session ID")
        check(m.paper != nil, "after Clear, the paper reference is kept")
        let earlier = "h\n\(idBefore),1,a\n\(idBefore),2,b\n"
        check(DensityModel.prefix(keeping: earlier, droppingSession: m.sessionID) == earlier,
              "Add to CSV after Clear keeps the earlier set's rows")

        // Settings carried over from the old bundle ID (0.2.00).
        let suite = "quickdensity.selftest.\(UUID().uuidString)"
        if let d = UserDefaults(suiteName: suite) {
            d.set("Status T", forKey: "mode")
            let copied = SettingsMigration.run(legacy: ["mode": "ISO Visual", "xrga": false], into: d)
            check(copied == 1 && d.string(forKey: "mode") == "Status T" && d.object(forKey: "xrga") as? Bool == false,
                  "old settings copied once, without overwriting new ones")
            check(SettingsMigration.run(legacy: ["condition": "M1"], into: d) == 0 && d.string(forKey: "condition") == nil,
                  "settings are carried over only on the first launch")
            d.removePersistentDomain(forName: suite)
        }
        // removePersistentDomain leaves an empty plist behind; delete it so test runs leave nothing.
        let leftover = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(suite).plist")
        try? FileManager.default.removeItem(at: leftover)

        // Clear paper (build 20).
        let p = DensityModel()
        let ref = PaperRef(number: 1, d: Densities(isoVisual: 0.08), time: Date())
        p.paper = ref
        p.readings = [Reading(number: 2, label: "", time: Date(), lab: [50, 0, 0], xyz: [18, 18, 18], d: Densities(isoVisual: 1.2),
                              paper: ref, isPaper: false, xrga: true, condition: .m0, calibratedAt: nil)]
        p.paperArmed = true
        p.clearPaper()
        check(p.paper == nil && !p.paperArmed, "Clear paper drops the paper reference and any armed paper read")
        check(p.readings.count == 1 && p.readings[0].paper == ref, "Clear paper keeps existing readings and their paper reference")
        check(p.nextNumber == 3, "Clear paper does not restart numbering")

        check(ColumnSpec.autosaveName(.isoVisual) != ColumnSpec.autosaveName(.statusT), "column widths saved separately per view")
        check(ColumnSpec.all(.isoVisual).last?.id == "lab", "Lab is the last column (takes the spare width)")

        print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
        return failures == 0 ? 0 : 1
    }
}

// MARK: - Settings carried over from the old bundle ID

/// Builds up to 20 used the bundle ID com.studiolagoena.quickdensity; from 0.2.00 it is
/// io.github.jscottyk.quickdensity. Settings live under the bundle ID, so on first launch the old
/// settings are copied once. Keys already set under the new ID are never overwritten.
enum SettingsMigration {
    static let legacyDomain = "com.studiolagoena.quickdensity"
    static let doneKey = "migratedFromLegacyBundleID"

    /// Returns the number of keys copied.
    @discardableResult
    static func run(legacy: [String: Any]?, into d: UserDefaults) -> Int {
        guard !d.bool(forKey: doneKey) else { return 0 }
        var n = 0
        for (k, v) in legacy ?? [:] where d.object(forKey: k) == nil {
            d.set(v, forKey: k); n += 1
        }
        d.set(true, forKey: doneKey)
        return n
    }

    static func runAtLaunch() {
        let d = UserDefaults.standard
        run(legacy: d.persistentDomain(forName: legacyDomain), into: d)
    }
}

// MARK: - Version

enum AppVersion {
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }
    /// e.g. "v0.1.00 Beta (1)"
    static var display: String { "v\(version) Beta (\(build))" }
}

// MARK: - Formatting helpers

func fmt(_ x: Double?, _ places: Int) -> String {
    guard let x else { return "–" }
    let s = String(format: "%.\(places)f", x)
    return s.hasPrefix("-") && Double(s) == 0 ? String(s.dropFirst()) : s
}

func csvField(_ s: String) -> String {
    var v = s
    if let f = v.first, "=+-@\t\r".contains(f) { v = "'" + v }
    return "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\""
}

/// CSV number: four decimals, never "-0.0000".
func csvNumber(_ x: Double?) -> String {
    guard let x else { return "" }
    let s = String(format: "%.4f", x)
    return s.hasPrefix("-") && Double(s) == 0 ? String(s.dropFirst()) : s
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

@discardableResult
func runQuiet(_ path: String, _ args: [String]) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run(); p.waitUntilExit(); return p.terminationStatus } catch { return -1 }
}

// MARK: - spotread session

final class SpotreadSession {
    private var process: Process?
    private var master: Int32 = -1
    private var source: DispatchSourceRead?
    private var log: FileHandle?
    private var logBytes = 0
    private static let logLimit = 20_000_000    // a stuck spotread once wrote 1.7 GB
    private(set) var stopping = false
    var onText: ((String) -> Void)?
    var onExit: ((Int32, Process.TerminationReason) -> Void)?

    func start(path: String, arguments: [String]) throws {
        func fail(_ msg: String) -> NSError { NSError(domain: "QuickDensity", code: 1, userInfo: [NSLocalizedDescriptionKey: msg]) }
        let m = posix_openpt(O_RDWR | O_NOCTTY)
        guard m >= 0 else { throw fail("Could not open a pseudo-terminal") }
        guard grantpt(m) == 0, unlockpt(m) == 0, let name = ptsname(m) else { close(m); throw fail("Could not set up the pseudo-terminal") }
        _ = fcntl(m, F_SETFD, FD_CLOEXEC)
        let s = open(String(cString: name), O_RDWR | O_NOCTTY)
        guard s >= 0 else { close(m); throw fail("Could not open the pseudo-terminal") }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.environment = ["TERM": "xterm", "LANG": "en_US.UTF-8", "HOME": NSHomeDirectory(),
                         "PATH": (path as NSString).deletingLastPathComponent + ":/opt/homebrew/bin:/usr/bin:/bin"]
        let h = FileHandle(fileDescriptor: s, closeOnDealloc: false)
        p.standardInput = h; p.standardOutput = h; p.standardError = h
        p.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus, reason = proc.terminationReason
            DispatchQueue.main.async {
                guard let self else { return }
                self.drain()                       // read any output still waiting before judging the exit
                self.source?.cancel(); self.source = nil
                self.writeLog("[exit status \(status), \(reason == .uncaughtSignal ? "signal" : "exit")]\n")
                try? self.log?.close(); self.log = nil
                self.onExit?(status, reason)
            }
        }
        openLog(arguments: arguments)
        do { try p.run() } catch { close(s); close(m); throw error }
        close(s)
        master = m
        process = p
        let src = DispatchSource.makeReadSource(fileDescriptor: m, queue: .main)
        src.setEventHandler { [weak self] in self?.readAvailable() }
        src.setCancelHandler { close(m) }          // the only place the master fd is closed
        src.resume()
        source = src
    }

    private func openLog(arguments: [String]) {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/QuickDensity")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let url = dir.appendingPathComponent("spotread-\(f.string(from: Date())).log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        log = try? FileHandle(forWritingTo: url)
        writeLog("[QuickDensity \(AppVersion.display)] [spotread \(arguments.joined(separator: " "))]\n")
    }

    private func writeLog(_ s: String) {
        guard let h = log, logBytes < Self.logLimit, let d = s.data(using: .utf8) else { return }
        logBytes += d.count
        try? h.write(contentsOf: d)
        if logBytes >= Self.logLimit { try? h.write(contentsOf: Data("\n[log stopped at 20 MB]\n".utf8)) }
    }

    @discardableResult
    private func readOnce() -> Bool {
        guard master >= 0 else { return false }
        var b = [UInt8](repeating: 0, count: 8192)
        let n = read(master, &b, b.count)
        if n < 0 && (errno == EINTR || errno == EAGAIN) { return false }
        if n <= 0 { source?.cancel(); source = nil; master = -1; return false }
        let text = String(decoding: b[0..<n], as: UTF8.self)
        writeLog(text)
        onText?(text)
        return true
    }

    private func readAvailable() { readOnce() }

    private func drain() {
        guard master >= 0 else { return }
        var fds = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
        while master >= 0, poll(&fds, 1, 0) > 0, readOnce() { fds.fd = master }
    }

    func send(_ s: String) {
        guard master >= 0 else { return }
        writeLog("[sent \(s.debugDescription)]\n")
        let bytes = Array(s.utf8)
        _ = bytes.withUnsafeBufferPointer { write(master, $0.baseAddress, $0.count) }
    }

    /// Asynchronous stop: q at the reading prompt, q again at "retry", then terminate if needed.
    func stop() {
        guard let p = process, p.isRunning else { return }
        stopping = true
        send("q")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.send("q") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { if p.isRunning { p.terminate() } }
    }

    /// Synchronous stop, for app quit.
    func stopNow() {
        guard let p = process, p.isRunning else { return }
        stopping = true
        // Read synchronously from here on. Safe only because this runs on the main thread: the
        // cancel handler that closes the fd is queued on main and cannot run until we return.
        source?.cancel(); source = nil
        send("q"); pump(0.4); send("q"); pump(1.5, until: { !p.isRunning })
        var how = "after q"
        if p.isRunning { p.terminate(); pump(1.0, until: { !p.isRunning }); how = "after SIGTERM" }
        if p.isRunning { kill(p.processIdentifier, SIGKILL); pump(0.5, until: { !p.isRunning }); how = "after SIGKILL" }
        if p.isRunning { writeLog("[still running at quit]\n") }
        else {
            let end = p.terminationReason == .uncaughtSignal ? "signal \(p.terminationStatus)" : "exit code \(p.terminationStatus)"
            writeLog("[ended: \(end), \(how)]\n")
        }
        master = -1    // the cancelled source's handler (captured fd) closes it; nothing here may use it again
        try? log?.close(); log = nil
    }

    /// Reads and logs output for up to `seconds`, without the main queue.
    private func pump(_ seconds: Double, until done: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(seconds)
        var b = [UInt8](repeating: 0, count: 8192)
        while Date() < end && !done() {
            guard master >= 0 else { usleep(50_000); continue }
            var fds = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
            if poll(&fds, 1, 50) > 0 {
                let n = read(master, &b, b.count)
                if n > 0 { writeLog(String(decoding: b[0..<n], as: UTF8.self)) } else { usleep(50_000) }
            }
        }
    }
}

// MARK: - Model

enum DisplayMode: String, CaseIterable, Identifiable {
    case isoVisual = "ISO Visual", statusT = "Status T"
    var id: String { rawValue }
}

enum Condition: String, CaseIterable, Identifiable {
    case m0 = "M0", m1 = "M1", m2 = "M2"
    var id: String { rawValue }
    /// spotread's -F value, or nil for M0: M0 sends no -F at all, because some instruments
    /// (the original i1Pro) refuse any filter setting, even "none", and spotread then exits.
    var flag: String? {
        switch self { case .m0: return nil; case .m1: return "5"; case .m2: return "u" }
    }
    /// spotread's arguments for a session with this condition.
    func spotreadArguments(xrga: Bool) -> [String] {
        ["-d", "-A", xrga ? "X" : "N"] + (flag.map { ["-F", $0] } ?? [])
    }
    var title: String {
        switch self { case .m0: return "M0 (no filter)"; case .m1: return "M1 (D50, includes UV)"; case .m2: return "M2 (UV cut)" }
    }
}

enum DeviceState: Equatable {
    case starting, needsCalibration, calibrating, ready, reading
    case retry               // a reading failed; spotread waits for a key to try again
    case busy(String)        // the instrument is held by other software
    case stray               // another spotread is already running
    case failed(String)
    case noSpotread          // ArgyllCMS's spotread was not found
    case quarantined(String) // macOS blocks the downloaded Argyll; the folder to clear
    case stopped
}

struct PaperRef: Equatable {
    let number: Int
    let d: Densities
    let time: Date
}

struct Reading: Identifiable {
    let id = UUID()
    let number: Int
    var label: String
    let time: Date
    let lab: [Double]
    let xyz: [Double]
    let d: Densities
    let paper: PaperRef?    // the paper reference in force when this reading was taken
    let isPaper: Bool
    let xrga: Bool
    let condition: Condition
    let calibratedAt: Date?
    /// Darker than any print: the instrument was probably lifted or not on a surface.
    var suspect: Bool { Reading.isSuspect(d.isoVisual) }
    static func isSuspect(_ isoVisual: Double) -> Bool { isoVisual > 3.0 }
}

final class DensityModel: ObservableObject {
    @Published var state: DeviceState = .stopped
    @Published var readings: [Reading] = []          // every reading since the last Clear; the CSV holds all of them
    @Published var paper: PaperRef?
    @Published var paperArmed = false                // the next reading becomes the paper reference
    @Published var csvURL: URL?
    @Published var lastCalibrated: Date?
    @Published var lastMessage = ""
    @Published var mode: DisplayMode = DisplayMode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .isoVisual {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "mode") }
    }
    @Published var paperRelative: Bool = (UserDefaults.standard.object(forKey: "paperRelative") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(paperRelative, forKey: "paperRelative") }
    }
    @Published var xrga: Bool = (UserDefaults.standard.object(forKey: "xrga") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(xrga, forKey: "xrga"); measurementBasisChanged() }
    }
    @Published var condition: Condition = Condition(rawValue: UserDefaults.standard.string(forKey: "condition") ?? "") ?? .m0 {
        didSet { UserDefaults.standard.set(condition.rawValue, forKey: "condition"); measurementBasisChanged() }
    }

    private var session: SpotreadSession?
    private var splitter = LineSplitter()
    private var assembler = ReadingAssembler()
    private var recentLines: [String] = []
    private var usbErrors = 0
    private var usbLost = false
    private var noInstrument = false     // spotread said no instrument was detected
    private var filterUnsupported = false    // the instrument refused the -F filter setting
    private var watchdog: DispatchWorkItem?
    private var csvWork: DispatchWorkItem?
    // The settings of the running session (they may differ from the stored settings during a restart).
    private var sessionXRGA = true
    private var sessionCondition = Condition.m0

    var visibleReadings: [Reading] { readings }
    var basis: String { "\(sessionCondition.rawValue) · XRGA \(sessionXRGA ? "on" : "off") · D50, 2°" }
    /// Readings not yet confirmed written to a CSV file (a failed write leaves them unsaved).
    var unsavedCount: Int { readings.filter { $0.number > savedThrough || dirtyLabels.contains($0.number) }.count }
    @Published private(set) var savedThrough = 0          // highest reading number written to the CSV
    @Published private(set) var dirtyLabels: Set<Int> = []  // relabelled since the last successful write
    private var csvPrefix = ""           // existing file content kept when adding to a file
    private var sessionFileURL: URL?     // the file this session has already written to
    /// Start of the current set of readings: the app's launch, or the last Clear (build 19).
    /// It is the CSV's session ID, so each set is its own session in a file.
    private(set) var sessionStart = Date()

    // MARK: session control

    /// The spotread this session uses; found again at each start.
    @Published private(set) var spotreadPath: String?

    func start() {
        guard session == nil else { return }
        guard let path = SpotreadLocator.locate() else {
            spotreadPath = nil
            state = .noSpotread
            return
        }
        spotreadPath = path
        if SpotreadLocator.isQuarantined(path) {
            state = .quarantined(SpotreadLocator.quarantineRoot(path))
            return
        }
        if NSWorkspace.shared.runningApplications.contains(where: { $0.localizedName == "i1Profiler" }) {
            state = .busy("i1Profiler has the i1Pro 3. Quit i1Profiler, then click Retry.")
            return
        }
        if runQuiet("/usr/bin/pgrep", ["-x", "spotread"]) == 0 { state = .stray; return }
        if runQuiet("/usr/bin/pgrep", ["-f", "i1Pro3 -plugin"]) == 0 {
            state = .busy("X-Rite's device service is holding the i1Pro 3. Open i1Profiler, quit it, then click Retry.")
            return
        }

        splitter = LineSplitter(); assembler.reset(); recentLines = []
        usbErrors = 0; usbLost = false; noInstrument = false; filterUnsupported = false
        sessionXRGA = xrga; sessionCondition = condition
        state = .starting
        let s = SpotreadSession()
        s.onText = { [weak self] in self?.handle(text: $0) }
        s.onExit = { [weak self] st, re in self?.sessionEnded(status: st, reason: re) }
        do {
            try s.start(path: path, arguments: sessionCondition.spotreadArguments(xrga: sessionXRGA))
            session = s
            arm(30, "spotread did not respond after starting.")    // the i1Pro 3 takes about 12 s to start
        } catch {
            let code = (error as NSError).code
            if (error as NSError).domain == NSPOSIXErrorDomain && code == 86 {    // EBADARCH
                state = .failed("This copy of ArgyllCMS (\(path)) is built for Intel Macs, and Rosetta is not installed. Install Rosetta (in Terminal: softwareupdate --install-rosetta), or install ArgyllCMS with Homebrew: brew install argyll-cms. Then click Restart.")
            } else {
                state = .failed("Could not start spotread at \(path): \(error.localizedDescription)")
            }
        }
    }

    /// Lets the user point at spotread (for an Argyll folder the search does not cover).
    func chooseSpotread() {
        let panel = NSOpenPanel()
        panel.message = "Choose spotread. It is in the bin folder inside the ArgyllCMS folder (for example Argyll_V3.5.0/bin)."
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = false; panel.treatsFilePackagesAsDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var path = url.path
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path + "/bin/spotread", isDirectory: &isDir) { path += "/bin/spotread" }
        guard (path as NSString).lastPathComponent == "spotread" else {
            lastMessage = "That is not spotread. Choose the file named spotread in ArgyllCMS's bin folder."
            return
        }
        UserDefaults.standard.set(path, forKey: SpotreadLocator.defaultsKey)
        restart()
    }

    /// Forgets a chosen path and searches again.
    func findSpotreadAutomatically() {
        UserDefaults.standard.removeObject(forKey: SpotreadLocator.defaultsKey)
        restart()
    }

    /// Clears macOS's downloaded-from-the-internet mark from the Argyll folder, at the user's click.
    func allowArgyll(_ folder: String) {
        let status = runQuiet("/usr/bin/xattr", ["-dr", "com.apple.quarantine", folder])
        if status != 0 {
            state = .failed("Could not clear the mark on \(folder). In Terminal, run:\nxattr -dr com.apple.quarantine \"\(folder)\"\nthen click Restart.")
            return
        }
        start()
    }

    func restart() {
        cancelWatchdog()
        guard let s = session else { start(); return }
        state = .starting
        s.onExit = { [weak self] _, _ in self?.session = nil; self?.start() }
        s.stop()
    }

    func stopStrayAndStart() {
        runQuiet("/usr/bin/pkill", ["-x", "spotread"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.start() }
    }

    /// Writes a pending (debounced) label change now.
    func flushPendingCSV() { if csvWork != nil { csvWork?.cancel(); csvWork = nil; writeCSV() } }

    func shutdown() {
        cancelWatchdog()
        flushPendingCSV()   // don't lose a label typed just before quitting
        session?.stopNow()
    }

    static let settingsChangedMessage = "Measurement settings changed: calibrate again and re-read the paper."
    static let rereadPaperMessage = "Now read the paper again: the earlier paper reading was taken with different settings."

    /// The message to show once calibration completes. Calibration messages clear; the
    /// settings-changed line becomes a re-read-the-paper line if one is still needed (build 17).
    static func messageAfterCalibration(_ msg: String, paperRelative: Bool, hasPaper: Bool) -> String {
        if msg.hasPrefix("Calibrat") || msg.hasPrefix("That reading") { return "" }
        if msg == settingsChangedMessage { return paperRelative && !hasPaper ? rereadPaperMessage : "" }
        return msg
    }

    private func measurementBasisChanged() {
        paper = nil
        paperArmed = false
        lastMessage = Self.settingsChangedMessage
        restart()
    }

    private func sessionEnded(status: Int32, reason: Process.TerminationReason) {
        cancelWatchdog()
        let wasStopping = session?.stopping ?? false
        session = nil
        if let rest = splitter.remainder() { recentLines.append(rest) }
        if usbLost { state = .failed(Self.usbLostMessage); return }
        if wasStopping { state = .stopped; return }
        if noInstrument { state = .failed(SpotreadNotice.noInstrumentMessage); return }
        if filterUnsupported { state = .failed(SpotreadNotice.filterUnsupportedMessage(sessionCondition)); return }
        let text = recentLines.joined(separator: "\n")
        if text.contains("Device being used") || text.contains("0xe00002c5") || text.contains("usb_open_port") {
            state = .busy("The i1Pro 3 is held by other software. If i1Profiler is closed, open it and quit it once, then click Retry.")
        } else if text.contains("error from calibration") {
            state = .failed("Calibration failed. Check the i1Pro 3 is on its white tile, then click Restart.")
        } else {
            let how = reason == .uncaughtSignal ? "was stopped by signal \(status)" : "exited (status \(status))"
            state = .failed("spotread \(how). Your readings are kept.\n" + recentLines.suffix(3).joined(separator: "\n"))
        }
    }

    // MARK: watchdog

    private func arm(_ seconds: Double, _ message: String) {
        cancelWatchdog()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.session != nil else { return }
            self.state = .failed("\(message) Click Restart.\n" + self.recentLines.suffix(3).joined(separator: "\n"))
        }
        watchdog = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    private func cancelWatchdog() { watchdog?.cancel(); watchdog = nil }

    // MARK: actions

    func calibrate() {
        switch state {
        case .needsCalibration:
            state = .calibrating
            session?.send(" ")
            arm(30, "Calibration did not finish.")
        case .ready:
            state = .calibrating            // spotread answers 'k' with the calibration prompt
            session?.send("k")
            arm(15, "spotread did not ask for calibration.")
        default: break
        }
    }

    func read() {
        guard state == .ready || state == .retry else { return }
        state = .reading
        session?.send(" ")
        arm(20, "The reading did not finish.")
    }

    func togglePaperArm() { paperArmed.toggle() }

    /// Clear Paper (build 20): drops the paper reference without quitting. Readings already taken keep
    /// the paper they were taken against, so their paper-relative values and CSV rows do not change.
    /// Readings from now on are absolute until paper is read again. Clear (the set) is unaffected.
    func clearPaper() {
        paper = nil
        paperArmed = false
    }

    /// Clear (build 19): ends the current set. Numbering starts again at 1, the file being saved to
    /// is finished, and the next New CSV… holds only readings taken after the clear.
    /// Unsaved readings are offered for saving first. The paper reference is kept.
    func clearReadings() {
        flushPendingCSV()
        if unsavedCount > 0 {
            let a = NSAlert()
            a.messageText = "\(unsavedCount) reading\(unsavedCount == 1 ? "" : "s") not saved"
            a.informativeText = "Clear starts numbering again at 1, and the next CSV file holds only the readings taken after it. Save these readings first?"
            a.addButton(withTitle: "Save as CSV…")
            a.addButton(withTitle: "Clear without saving")
            a.addButton(withTitle: "Cancel")
            switch a.runModal() {
            case .alertFirstButtonReturn:
                newCSV()
                guard csvURL != nil, unsavedCount == 0 else { return }
            case .alertSecondButtonReturn: break
            default: return
            }
        }
        startNewSet()
    }

    /// Resets the readings, numbering and file for a new set. No dialogs (exercised by --selftest).
    func startNewSet(at date: Date = Date()) {
        readings = []
        savedThrough = 0
        dirtyLabels = []
        csvURL = nil
        csvPrefix = ""
        sessionFileURL = nil
        sessionStart = date
        lastMessage = ""
    }

    /// The number the next reading gets.
    var nextNumber: Int { (readings.map(\.number).max() ?? 0) + 1 }

    /// New CSV…: a save dialog. Picking an existing file there means replacing it (macOS asks first).
    func newCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType.commaSeparatedText]
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmm"
        panel.nameFieldStringValue = "density-\(f.string(from: Date())).csv"
        panel.message = "Every reading from this session is saved here, including ones already taken. To add to a file you already have, use Add to CSV… instead."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // The file this session already writes to: keep going with what it holds.
        if url.standardizedFileURL == sessionFileURL?.standardizedFileURL { csvURL = url; writeCSV(); return }
        csvPrefix = ""
        csvURL = url
        writeCSV()
    }

    /// Add to CSV…: pick an existing QuickDensity file. Its readings are kept and this session's go after them.
    func addToCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType.commaSeparatedText]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add to File"
        panel.message = "Choose a QuickDensity CSV. Its readings are kept, and this session's readings are added after them."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if url.standardizedFileURL == sessionFileURL?.standardizedFileURL { csvURL = url; writeCSV(); return }
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else {
            cannotAdd(url, "It is not UTF-8 text."); return
        }
        var existing = DensityModel.normalizedCSV(raw)
        if DensityModel.headerLine(existing) == DensityModel.headerBeforeSuspect {
            existing = DensityModel.upgradedToSuspect(existing)
        }
        if !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && DensityModel.headerLine(existing) != DensityModel.csvHeader {
            cannotAdd(url, "Its columns differ from this version of QuickDensity (files from builds 1 and 2 have no session column)."); return
        }
        csvPrefix = DensityModel.prefix(keeping: existing, droppingSession: sessionID)
        csvURL = url
        writeCSV()
    }

    private func cannotAdd(_ url: URL, _ why: String) {
        let a = NSAlert()
        a.messageText = "Readings can't be added to \(url.lastPathComponent)"
        a.informativeText = why + " The file has not been changed. Use New CSV… to start a new file."
        a.runModal()
    }

    func stopSaving() { csvURL = nil }

    /// Strips a UTF-8 byte-order mark and converts CRLF / CR line ends to LF.
    static func normalizedCSV(_ s: String) -> String {
        var t = s
        if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
        return t.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// The session's ID as written in the CSV's first column.
    var sessionID: String {
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime]; iso.timeZone = .current
        return iso.string(from: sessionStart)
    }

    /// Existing file content to keep when adding: every line except rows from this same session
    /// (so a file this session already wrote to never gets its rows twice).
    static func prefix(keeping normalized: String, droppingSession id: String) -> String {
        let kept = normalized.components(separatedBy: "\n").filter { !$0.isEmpty && !$0.hasPrefix(id + ",") }
        return kept.isEmpty ? "" : kept.joined(separator: "\n") + "\n"
    }

    /// The header written by builds 3–9, before the suspect column.
    static var headerBeforeSuspect: String { String(csvHeader.dropLast(",suspect".count)) }

    /// A builds 3–9 file brought up to the current columns: new header, and an empty suspect value on each row.
    static func upgradedToSuspect(_ normalized: String) -> String {
        var lines = normalized.components(separatedBy: "\n")
        for i in lines.indices where !lines[i].isEmpty {
            lines[i] = i == 0 ? csvHeader : lines[i] + ","
        }
        return lines.joined(separator: "\n")
    }

    static func headerLine(_ normalized: String) -> String {
        (normalized.components(separatedBy: "\n").first ?? "").trimmingCharacters(in: .whitespaces)
    }

    func label(for id: UUID) -> String { readings.first(where: { $0.id == id })?.label ?? "" }

    func relabel(_ id: UUID, _ label: String) {
        if let i = readings.firstIndex(where: { $0.id == id }) {
            readings[i].label = label
            if readings[i].number <= savedThrough { dirtyLabels.insert(readings[i].number) }   // unsaved until written
            scheduleCSV()
        }
    }

    // MARK: spotread output

    private func handle(text: String) {
        for event in splitter.feed(text) {
            switch event {
            case .line(let l): handle(line: l)
            case .prompt(let k): handle(prompt: k)
            }
        }
    }

    static let usbLostMessage = "The i1Pro 3 stopped answering over USB, so spotread was stopped. Your readings are kept. Unplug the i1Pro 3, plug it back in, then click Restart."

    private func handle(line: String) {
        if SpotreadNotice.isUSBError(line) {
            usbErrors += 1
            if usbErrors >= 20 && !usbLost {
                usbLost = true
                lastMessage = ""       // an earlier calibration message no longer applies
                cancelWatchdog()
                state = .failed(Self.usbLostMessage)
                session?.stop()
            }
            return
        }
        if let msg = SpotreadNotice.calibrationFailure(line) { lastMessage = msg }
        recentLines.append(line)
        if SpotreadNotice.isNoInstrument(line) { noInstrument = true }
        if SpotreadNotice.isFilterUnsupported(line) { filterUnsupported = true }
        if recentLines.count > 8 { recentLines.removeFirst(recentLines.count - 8) }
        assembler.take(line: line)
        if line.contains("Calibration complete") {
            lastCalibrated = Date()
            lastMessage = Self.messageAfterCalibration(lastMessage, paperRelative: paperRelative, hasPaper: paper != nil)
        }
    }

    private func handle(prompt: PromptKind) {
        if session?.stopping == true { return }
        switch prompt {
        case .calibrate:
            assembler.reset()
            if state == .reading { lastMessage = "That reading did not happen. Calibrate, then read again." }
            cancelWatchdog()
            state = .needsCalibration
        case .read:
            cancelWatchdog()
            if let r = assembler.flush() {
                switch r {
                case .complete(let p): finish(p)
                case .rejected(let why):
                    lastMessage = "spotread's output for that reading was incomplete (\(why)). Read again; details are in ~/Library/Logs/QuickDensity."
                }
            } else if lastMessage.hasPrefix("That reading failed") {
                lastMessage = "Ready. Read again."
            }
            state = .ready
        case .retry:
            assembler.reset()
            cancelWatchdog()
            if state == .calibrating {
                lastMessage = "Calibration failed. Put the i1Pro 3 flat on its white tile and click Calibrate."
                state = .needsCalibration
            } else {
                lastMessage = "That reading failed. Place the instrument flat on the patch, then click Read to try again."
                state = .retry
            }
        }
    }

    private func finish(_ p: ParsedReading) {
        let isPaper = paperArmed
        paperArmed = false
        let n = nextNumber
        let r = Reading(number: n, label: isPaper ? "paper" : "", time: Date(), lab: p.lab, xyz: p.xyz, d: p.d,
                        paper: isPaper ? nil : paper, isPaper: isPaper, xrga: sessionXRGA,
                        condition: sessionCondition, calibratedAt: lastCalibrated)
        readings.append(r)
        if isPaper { paper = PaperRef(number: n, d: p.d, time: r.time) }
        lastMessage = r.suspect
            ? "Reading #\(n) is darker than any print (ISO Visual \(fmt(p.d.isoVisual, 2))). Was the i1Pro 3 on the surface? The reading is kept and marked ⚠ in the table and as suspect in the CSV."
                + (isPaper ? " It was taken as the paper reference: click Read paper and read the paper again." : "")
            : ""
        NSSound(named: "Tink")?.play()
        writeCSV()
    }

    // MARK: CSV

    private func scheduleCSV() {
        csvWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.writeCSV() }
        csvWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    static var csvHeader: String {
        var head = ["session", "number", "label", "time", "is_paper", "condition", "xrga", "calibrated_at", "L", "a", "b", "X", "Y", "Z",
                    "iso_visual", "type1", "type2"]
        for st in ["A", "M", "T", "E"] { for ch in ["C", "M", "Y", "V"] { head.append("status_\(st)_\(ch)") } }
        head += ["paper_ref_number", "paper_iso_visual", "rel_iso_visual",
                 "rel_status_T_C", "rel_status_T_M", "rel_status_T_Y", "rel_status_T_V", "suspect"]
        return head.joined(separator: ",")
    }

    private func writeCSV() {
        csvWork = nil
        guard let url = csvURL, !readings.isEmpty else { return }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = .current
        func f(_ x: Double?) -> String { csvNumber(x) }
        var rows: [String] = csvPrefix.isEmpty ? [DensityModel.csvHeader] : []
        for r in readings {
            var c = [sessionID, String(r.number), csvField(r.label), iso.string(from: r.time), r.isPaper ? "1" : "0",
                     r.condition.rawValue, r.xrga ? "1" : "0", r.calibratedAt.map { iso.string(from: $0) } ?? ""]
            c += (0..<3).map { f(r.lab[safe: $0]) }
            c += (0..<3).map { f(r.xyz[safe: $0]) }
            c += [f(r.d.isoVisual), f(r.d.type1), f(r.d.type2)]
            for s in [r.d.statusA, r.d.statusM, r.d.statusT, r.d.statusE] { c += (0..<4).map { f(s[safe: $0]) } }
            if let p = r.paper {
                c += [String(p.number), f(p.d.isoVisual), f(r.d.isoVisual - p.d.isoVisual)]
                c += (0..<4).map { i in f(r.d.statusT[safe: i].flatMap { a in p.d.statusT[safe: i].map { a - $0 } }) }
            } else { c += Array(repeating: "", count: 7) }
            c.append(r.suspect ? "1" : "0")
            rows.append(c.joined(separator: ","))
        }
        do {
            try (csvPrefix + rows.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
            savedThrough = readings.map(\.number).max() ?? 0
            dirtyLabels = []
            sessionFileURL = url
        } catch {
            lastMessage = "Could not write the CSV file: \(error.localizedDescription). These readings are not saved."
        }
    }
}

// MARK: - Views

func relative(_ r: Reading, _ i: Int) -> Double? {
    r.paper.flatMap { p in r.d.statusT[safe: i].flatMap { a in p.d.statusT[safe: i].map { a - $0 } } }
}

struct StatusBar: View {
    @ObservedObject var m: DensityModel
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(color).frame(width: 10, height: 10).padding(.top, 4)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
            switch m.state {
            case .needsCalibration:
                Button("Calibrate") { m.calibrate() }.keyboardShortcut(.defaultAction)
            case .ready:
                Button("Calibrate") { m.calibrate() }
            case .retry:
                Button("Read") { m.read() }.keyboardShortcut(.defaultAction)
            case .stray:
                Button("Stop it and start") { m.stopStrayAndStart() }
            case .busy, .stopped:
                Button("Retry") { m.restart() }
            case .noSpotread:
                Button("Choose spotread…") { m.chooseSpotread() }
            case .quarantined(let folder):
                Button("Allow ArgyllCMS") { m.allowArgyll(folder) }.keyboardShortcut(.defaultAction)
            default: EmptyView()
            }
            Button("Restart") { m.restart() }.help("Restart spotread")
        }
    }
    var color: Color {
        switch m.state {
        case .ready: return .green
        case .needsCalibration, .calibrating, .reading, .starting, .retry: return .orange
        default: return .red
        }
    }
    var text: String {
        let t = DateFormatter(); t.timeStyle = .short
        switch m.state {
        case .starting: return "Starting spotread…"
        case .needsCalibration: return "Place the i1Pro 3 on its white tile, then click Calibrate."
        case .calibrating: return "Calibrating…"
        case .ready: return "Ready" + (m.lastCalibrated.map { " · calibrated \(t.string(from: $0))" } ?? "")
            + " · press the instrument button to read"
        case .reading: return "Reading…"
        case .retry: return "Waiting to retry the failed reading. Click Read, or Restart to recalibrate."
        case .busy(let s): return s
        case .stray: return "Another spotread is already running and may hold the i1Pro 3. Stopping it also stops any spotread open in Terminal."
        case .failed(let s): return s
        case .noSpotread: return "ArgyllCMS not found. Install it with Homebrew (brew install argyll-cms) and click Restart. Downloaded it from argyllcms.com? Click Choose spotread… and pick bin/spotread in the Argyll_V… folder."
        case .quarantined(let f): return "macOS is blocking ArgyllCMS because it was downloaded from the web. Click Allow ArgyllCMS to clear the download mark from \(f)."
        case .stopped: return "spotread is not running."
        }
    }
}

struct BigReadout: View {
    @ObservedObject var m: DensityModel
    var body: some View {
        let r = m.visibleReadings.last
        VStack(spacing: 6) {
            if let r {
                let useRel = m.paperRelative && !r.isPaper && r.paper != nil
                let kind = r.isPaper ? "PAPER"
                    : useRel ? "PAPER-RELATIVE"
                    : (m.paperRelative && r.paper == nil ? "ABSOLUTE · READ PAPER TO SEE PAPER-RELATIVE" : "ABSOLUTE")
                Text((r.suspect ? "⚠ NO SURFACE? · " : "") + kind)
                    .font(.caption.weight(.semibold)).foregroundStyle(r.suspect ? .orange : .secondary).tracking(1)
                switch m.mode {
                case .isoVisual:
                    let v = useRel ? r.d.isoVisual - r.paper!.d.isoVisual : r.d.isoVisual
                    Text(fmt(v, 3)).font(.system(size: 72, weight: .light, design: .rounded)).monospacedDigit()
                    if useRel { Text("absolute \(fmt(r.d.isoVisual, 3))").font(.callout).foregroundStyle(.secondary).monospacedDigit() }
                case .statusT:
                    HStack(spacing: 28) {
                        ForEach(0..<4, id: \.self) { i in
                            VStack {
                                Text(["C", "M", "Y", "V"][i]).font(.caption).foregroundStyle(.secondary)
                                Text(fmt(useRel ? relative(r, i) : r.d.statusT[safe: i], 3))
                                    .font(.system(size: 44, weight: .light, design: .rounded)).monospacedDigit()
                            }
                        }
                    }
                    if useRel {
                        Text("absolute " + r.d.statusT.map { fmt($0, 3) }.joined(separator: "  "))
                            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Text("#\(r.number) · Lab \(fmt(r.lab[safe: 0], 1))  \(fmt(r.lab[safe: 1], 1))  \(fmt(r.lab[safe: 2], 1))")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            } else {
                Text("—").font(.system(size: 72, weight: .light, design: .rounded)).foregroundStyle(.tertiary)
                Text("No readings yet").font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 170)
    }
}

/// The readings table (build 19): an AppKit NSTableView, so dragged column widths are kept
/// between launches (SwiftUI's Table refitted them to the window at each launch).
/// Widths are saved separately for ISO Visual and Status T. Lab, the last column, takes the
/// spare width, so the widths of the other columns stay as dragged.
struct ReadingsTable: View {
    @ObservedObject var m: DensityModel
    var body: some View {
        ReadingsTableView(m: m, mode: m.mode, rows: m.visibleReadings.reversed().map(\.id))
            .id(m.mode)    // a new table, with that view's saved widths, on ISO Visual / Status T
    }
}

struct ColumnSpec {
    let id: String, title: String, width: CGFloat, min: CGFloat, max: CGFloat, tip: String
    static func all(_ mode: DisplayMode) -> [ColumnSpec] {
        let iso = mode == .isoVisual
        return [
            ColumnSpec(id: "number", title: "#", width: 44, min: 36, max: 80, tip: "Reading number. ⚠ marks a reading darker than any print."),
            ColumnSpec(id: "label", title: "Label", width: iso ? 240 : 110, min: 90, max: 2000, tip: "Click to name a reading. The label is saved to the CSV."),
            ColumnSpec(id: "time", title: "Time", width: 70, min: 50, max: 120, tip: ""),
            ColumnSpec(id: "d", title: iso ? "D" : "D  C / M / Y / V", width: iso ? 60 : 170, min: 50, max: iso ? 120 : 260, tip: ""),
            ColumnSpec(id: "rel", title: "− paper", width: iso ? 70 : 170, min: 50, max: iso ? 120 : 260, tip: "Density minus the paper reading"),
            ColumnSpec(id: "lab", title: "Lab", width: 130, min: 110, max: 2000, tip: ""),
        ]
    }
    /// The key AppKit saves the widths under, one per view.
    static func autosaveName(_ mode: DisplayMode) -> String { mode == .isoVisual ? "ReadingsTable.isoVisual" : "ReadingsTable.statusT" }
}

final class LabelField: NSTextField { var readingID: UUID? }

struct ReadingsTableView: NSViewRepresentable {
    let m: DensityModel
    let mode: DisplayMode
    let rows: [UUID]          // newest first

    func makeCoordinator() -> Coordinator { Coordinator(m: m, mode: mode) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.style = .fullWidth
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 24
        table.allowsColumnReordering = false
        table.allowsColumnResizing = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        for s in ColumnSpec.all(mode) {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(s.id))
            c.title = s.title
            c.width = s.width; c.minWidth = s.min; c.maxWidth = s.max
            c.headerToolTip = s.tip.isEmpty ? nil : s.tip
            c.resizingMask = .userResizingMask
            table.addTableColumn(c)
        }
        // Set after the columns exist: AppKit then restores the saved widths and saves each drag.
        table.autosaveName = ColumnSpec.autosaveName(mode)
        table.autosaveTableColumns = true
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        context.coordinator.table = table
        context.coordinator.rows = rows
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.m = m
        guard rows != c.rows else { return }    // a label edit changes no rows: leave the field being typed in alone
        let newest = rows.first
        let isNew = newest != nil && newest != c.rows.first && !c.rows.contains(newest!)
        c.rows = rows
        c.table?.reloadData()
        // A new reading: put the cursor in its label field, ready to type. Paper is already labelled.
        if isNew, let id = newest, let r = m.readings.first(where: { $0.id == id }), !r.isPaper {
            DispatchQueue.main.async { c.focusLabel(row: 0) }
        }
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
        var m: DensityModel
        let mode: DisplayMode
        var rows: [UUID] = []
        weak var table: NSTableView?
        init(m: DensityModel, mode: DisplayMode) { self.m = m; self.mode = mode }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func reading(_ row: Int) -> Reading? {
            guard let id = rows[safe: row] else { return nil }
            return m.readings.first(where: { $0.id == id })
        }

        func focusLabel(row: Int) {
            guard let t = table, row < t.numberOfRows,
                  let f = t.view(atColumn: t.column(withIdentifier: .init("label")), row: row, makeIfNecessary: true) as? LabelField
            else { return }
            t.scrollRowToVisible(row)
            t.window?.makeFirstResponder(f)
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let col = tableColumn?.identifier.rawValue, let r = reading(row) else { return nil }
            if col == "label" {
                let f = (tableView.makeView(withIdentifier: .init("labelCell"), owner: nil) as? LabelField) ?? {
                    let f = LabelField()
                    f.identifier = .init("labelCell")
                    f.isBezeled = true; f.bezelStyle = .roundedBezel
                    f.isEditable = true; f.isSelectable = true
                    f.placeholderString = "Add label"
                    f.toolTip = "Click to name this reading. The label is saved to the CSV."
                    f.lineBreakMode = .byTruncatingTail
                    f.cell?.usesSingleLineMode = true
                    f.delegate = self
                    return f
                }()
                f.readingID = r.id
                f.stringValue = r.label
                return f
            }
            let cell = (tableView.makeView(withIdentifier: .init("textCell"), owner: nil) as? NSTextField) ?? {
                let f = NSTextField(labelWithString: "")
                f.identifier = .init("textCell")
                f.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
                f.lineBreakMode = .byTruncatingTail
                return f
            }()
            cell.textColor = .labelColor
            cell.toolTip = nil
            let iso = mode == .isoVisual
            switch col {
            case "number":
                cell.stringValue = r.suspect ? "⚠ \(r.number)" : "\(r.number)"
                if r.suspect { cell.textColor = .systemOrange; cell.toolTip = "Darker than any print: was the i1Pro 3 on the surface?" }
            case "time":
                cell.stringValue = Self.time.string(from: r.time)
            case "d":
                cell.stringValue = iso ? fmt(r.d.isoVisual, 2) : r.d.statusT.map { fmt($0, 2) }.joined(separator: "  ")
            case "rel":
                if let p = r.paper {
                    cell.stringValue = iso ? fmt(r.d.isoVisual - p.d.isoVisual, 2)
                        : (0..<4).map { fmt(relative(r, $0), 2) }.joined(separator: "  ")
                } else { cell.stringValue = "" }
            case "lab":
                cell.stringValue = r.lab.prefix(3).map { fmt($0, 1) }.joined(separator: "  ")
            default:
                cell.stringValue = ""
            }
            return cell
        }

        static let time: DateFormatter = { let f = DateFormatter(); f.dateStyle = .none; f.timeStyle = .short; return f }()

        // Each keystroke in a label is passed to the model, which writes the CSV shortly after.
        func controlTextDidChange(_ obj: Notification) {
            guard let f = obj.object as? LabelField, let id = f.readingID else { return }
            m.relabel(id, f.stringValue)
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    }
}

struct ContentView: View {
    @ObservedObject var m: DensityModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StatusBar(m: m)
            Divider()
            HStack {
                Picker("Show", selection: $m.mode) {
                    ForEach(DisplayMode.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).frame(width: 260)
                Spacer()
                Picker("Condition", selection: $m.condition) {
                    ForEach(Condition.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.menu).fixedSize()
                .disabled(m.state == .reading || m.state == .calibrating)
                .help("M0: tungsten light, UV not controlled. M1: D50 daylight, including UV, so brighteners show. M2: UV removed, so brighteners do not show. Changing it restarts spotread: calibrate again and re-read the paper.")
                Spacer()
                Toggle("Paper-relative", isOn: $m.paperRelative)
            }
            HStack {
                if let p = m.paper {
                    Text("Paper #\(p.number) · \(p.time.formatted(date: .omitted, time: .shortened)) · " +
                         (m.mode == .isoVisual ? fmt(p.d.isoVisual, 3) : p.d.statusT.map { fmt($0, 3) }.joined(separator: " ")))
                        .monospacedDigit()
                } else {
                    Text("Paper: not read").foregroundStyle(.secondary)
                }
                Button(m.paperArmed ? "Cancel paper read" : "Read paper") { m.togglePaperArm() }
                if m.paper != nil {
                    Button("Clear paper") { m.clearPaper() }
                        .disabled(m.state == .reading)
                        .help("Drops the paper reference. Readings already taken keep their paper-relative values; readings from now on are absolute until you read paper again.")
                }
                Spacer()
                Text(m.basis).font(.caption).foregroundStyle(.secondary)
                Button("Read") { m.read() }.disabled(m.state != .ready && m.state != .retry)
            }
            if m.paperArmed {
                Text("The next reading will be the paper reference. Place the i1Pro 3 on bare paper and press its button.")
                    .font(.callout).foregroundStyle(.blue)
            }
            BigReadout(m: m)
            if !m.lastMessage.isEmpty {
                Text(m.lastMessage).font(.callout).foregroundStyle(.orange)
            }
            ReadingsTable(m: m).frame(minHeight: 180)
            HStack {
                if let u = m.csvURL {
                    Text("Saving to").font(.callout)
                    Text(u.path(percentEncoded: false)).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Button("Stop saving") { m.stopSaving() }
                        .help("Readings from now on are not written. The file keeps what it has.")
                } else {
                    Button("New CSV…") { m.newCSV() }
                        .help("Save this session's readings to a new file.")
                    Button("Add to CSV…") { m.addToCSV() }
                        .help("Add this session's readings to a QuickDensity CSV you already have.")
                }
                Spacer()
                Button("Clear") { m.clearReadings() }.disabled(m.visibleReadings.isEmpty)
                    .help("Starts a new set: numbering starts again at 1, and the next CSV file holds only readings taken after this. Readings already saved stay in their file.")
                Text(AppVersion.display).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .help("QuickDensity version and build number")
            }
        }
        .padding(18)
        .frame(minWidth: 680, minHeight: 660)
    }
}

struct SettingsView: View {
    @ObservedObject var m: DensityModel
    var body: some View {
        Form {
            Toggle("XRGA conversion (matches X-Rite software)", isOn: $m.xrga)
            Text("Changing this restarts spotread. You will need to calibrate again and re-read the paper. The measurement condition (M0/M1/M2) is in the main window.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            LabeledContent("spotread") {
                Text(m.spotreadPath ?? "not found").font(.caption).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Choose…") { m.chooseSpotread() }
                Button("Find automatically") { m.findSpotreadAutomatically() }
            }
            Text("QuickDensity looks for ArgyllCMS from Homebrew, MacPorts, or an Argyll_V… folder downloaded from argyllcms.com. Choose spotread yourself if it is somewhere else.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20).frame(width: 460)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: DensityModel?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model?.flushPendingCSV()
        guard let m = model, m.unsavedCount > 0 else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "\(m.unsavedCount) reading\(m.unsavedCount == 1 ? "" : "s") not saved"
        a.informativeText = "Save them to a CSV file before quitting?"
        a.addButton(withTitle: "Save as CSV…")
        a.addButton(withTitle: "Quit without saving")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn:
            m.newCSV()
            return m.csvURL != nil ? .terminateNow : .terminateCancel
        case .alertSecondButtonReturn: return .terminateNow
        default: return .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) { model?.shutdown() }
}

@main
struct QuickDensityApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = DensityModel()

    init() {
        if CommandLine.arguments.contains("--version") { print("QuickDensity \(AppVersion.display)"); exit(0) }
        if CommandLine.arguments.contains("--selftest") { exit(SelfTest.run()) }
        SettingsMigration.runAtLaunch()
    }

    var body: some Scene {
        Window("QuickDensity \(AppVersion.display)", id: "main") {
            ContentView(m: model)
                .onAppear { delegate.model = model; model.start() }
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About QuickDensity") {
                    NSApplication.shared.orderFrontStandardAboutPanel(options: [
                        .applicationVersion: "\(AppVersion.version) Beta",
                        .version: AppVersion.build,
                        .credits: NSAttributedString(string: "Quick spot density readings with an X-Rite i1Pro, using ArgyllCMS spotread."),
                    ])
                }
            }
            CommandMenu("Instrument") {
                Button("Calibrate") { model.calibrate() }.keyboardShortcut("k", modifiers: .command)
                Button("Read") { model.read() }.keyboardShortcut("r", modifiers: .command)
                Button(model.paperArmed ? "Cancel Paper Read" : "Read Paper") { model.togglePaperArm() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Divider()
                Button("Restart spotread") { model.restart() }.keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }
        Settings { SettingsView(m: model) }
    }
}
