// Spotread.swift: runs ArgyllCMS spotread for a small measuring app.
//
// Finds spotread, runs it in a pseudo-terminal, splits its output into lines and prompts, and
// handles calibration, timeouts and USB loss. Each app subclasses SpotreadController to say what
// to measure and what to do with a reading. Nothing here depends on the kind of reading.
import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Finding spotread

/// Where ArgyllCMS's spotread is. Homebrew is the documented install, but testers may have
/// MacPorts or the download from argyllcms.com unpacked somewhere in their home folder.
/// Order: <APPNAME>_SPOTREAD (a stand-in for testing, e.g. QUICKDENSITY_SPOTREAD), the path the user chose, Homebrew,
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
        return find(env: ProcessInfo.processInfo.environment[AppVersion.name.uppercased() + "_SPOTREAD"],
                    saved: UserDefaults.standard.string(forKey: defaultsKey),
                    home: NSHomeDirectory(),
                    isExecutable: { fm.isExecutableFile(atPath: $0) },
                    list: { (try? fm.contentsOfDirectory(atPath: $0)) ?? [] },
                    shellLookup: loginShellLookup)
    }

    /// `command -v spotread` in the user's login shell, for an Argyll bin folder added to PATH
    /// in .zprofile or .zshrc as Argyll's install notes suggest. Gives up after 3 seconds.
    static func loginShellLookup() -> String? {
        shellLookup(shell: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh", timeout: 3)
    }

    static func shellLookup(shell: String, timeout: Double) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-l", "-i", "-c", "command -v spotread"]
        let out = Pipe()
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        // Read only until the deadline: a background job started by .zshrc can hold the pipe open after the shell exits.
        let deadline = Date().addingTimeInterval(timeout)
        let fd = out.fileHandleForReading.fileDescriptor
        var data = Data(), b = [UInt8](repeating: 0, count: 4096)
        while Date() < deadline && data.count < 65_536 {
            var fds = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&fds, 1, 50) > 0 {
                let n = read(fd, &b, b.count)
                if n <= 0 { break }
                data.append(contentsOf: b[0..<n])
            } else if !p.isRunning { break }
        }
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate(); return nil }
        return spotreadPath(inShellOutput: String(decoding: data, as: UTF8.self))
    }

    /// The last line that is a full path to a file named spotread. Startup files can print other things.
    static func spotreadPath(inShellOutput text: String) -> String? {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .last { $0.hasPrefix("/") && ($0 as NSString).lastPathComponent == "spotread" }
    }

    /// True if macOS marked the file as downloaded from the internet. The argyllcms.com
    /// binaries are not signed by Apple, so macOS refuses to run them while this mark is set.
    static func isQuarantined(_ path: String) -> Bool {
        getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) >= 0
    }

    /// What to clear: the Argyll_V* folder if spotread is in its bin folder, otherwise the spotread file alone.
    /// Never spotread's own folder: that could be Downloads or the home folder, full of unrelated files.
    static func quarantineTarget(_ path: String) -> String {
        let bin = (path as NSString).deletingLastPathComponent
        let parent = (bin as NSString).deletingLastPathComponent
        return (bin as NSString).lastPathComponent == "bin" && isArgyllFolder(parent) ? parent : path
    }

    static func isArgyllFolder(_ path: String) -> Bool { argyllVersion((path as NSString).lastPathComponent) != nil }

    /// xattr's arguments for a target. Only an Argyll_V* folder is cleared recursively, and -s keeps
    /// xattr from following links out of it.
    static func clearQuarantineArguments(_ target: String) -> [String] {
        [isArgyllFolder(target) ? "-drs" : "-d", "com.apple.quarantine", target]
    }
}

// MARK: - Parser (pure, no UI; exercised by --selftest)

enum PromptKind: Equatable { case calibrate, read, retry }
enum ParserEvent: Equatable { case line(String), prompt(PromptKind) }

/// Splits spotread's pty output into lines and prompts.
/// Output arrives with \r\n line ends, and prompts end in ": " with no newline.
struct LineSplitter {
    private var buffer = String.UnicodeScalarView()
    static let longestLine = 65_536     // spotread's own lines are far shorter; more than this is not a line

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
        if String(buffer).utf8.count > LineSplitter.longestLine { buffer = String.UnicodeScalarView() }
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

/// The numbers after a marker in one of spotread's result lines.
func numbers(after marker: String, in line: String) -> [Double] {
    guard let r = line.range(of: marker) else { return [] }
    return line[r.upperBound...].split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
}

/// Recognises spotread messages the app must act on beyond prompts.
enum SpotreadNotice {
    /// spotread prints this when the instrument stops answering on USB. It then repeats it without end.
    /// spotread prints this, then its whole usage text, when no instrument is plugged in.
    static func isNoInstrument(_ line: String) -> Bool {
        line.contains("no instrument detected")
    }
    static let noInstrumentMessage = "No instrument found. Plug in the i1Pro, then click Restart."

    static func isWrongPosition(_ line: String) -> Bool { line.contains("sensor being in the wrong position") }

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

// MARK: - Version

enum AppVersion {
    static var name: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "QuickDensity" }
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

/// A quoted CSV field. Text a spreadsheet might run as a formula gets a leading apostrophe. Checked by
/// unicode scalar, after any leading spaces: a Character check misses "=" joined to a combining mark.
func csvField(_ s: String) -> String {
    var v = s
    let first = v.unicodeScalars.first { !CharacterSet.whitespacesAndNewlines.contains($0) }
    let risky = first.map { "=+-@\u{FF1D}\u{FF0B}\u{FF0D}\u{FF20}".unicodeScalars.contains($0) } ?? false
    if risky || v.unicodeScalars.first == "\t" || v.unicodeScalars.first == "\r" { v = "'" + v }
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

/// Reading and joining CSV files the app has written before.
enum CSVText {
    /// Strips a UTF-8 byte-order mark and converts CRLF / CR line ends to LF.
    static func normalizedCSV(_ s: String) -> String {
        var t = s
        if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
        return t.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// Existing file content to keep when adding: every line except rows from this same session
    /// (so a file this session already wrote to never gets its rows twice).
    static func prefix(keeping normalized: String, droppingSession id: String) -> String {
        let kept = normalized.components(separatedBy: "\n").filter { !$0.isEmpty && !$0.hasPrefix(id + ",") }
        return kept.isEmpty ? "" : kept.joined(separator: "\n") + "\n"
    }

    static func headerLine(_ normalized: String) -> String {
        (normalized.components(separatedBy: "\n").first ?? "").trimmingCharacters(in: .whitespaces)
    }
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
        func fail(_ msg: String) -> NSError { NSError(domain: AppVersion.name, code: 1, userInfo: [NSLocalizedDescriptionKey: msg]) }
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

    static let logsKept = 20
    /// The app's own session logs beyond the newest `keeping`. Their names sort by date.
    static func oldLogs(_ names: [String], keeping: Int) -> [String] {
        let logs = names.filter { $0.range(of: #"^spotread-\d{8}-\d{6}\.log$"#, options: .regularExpression) != nil }
        return Array(logs.sorted().dropLast(keeping))
    }

    private func openLog(arguments: [String]) {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/\(AppVersion.name)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in Self.oldLogs((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [], keeping: Self.logsKept - 1) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let url = dir.appendingPathComponent("spotread-\(f.string(from: Date())).log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        log = try? FileHandle(forWritingTo: url)
        writeLog("[\(AppVersion.name) \(AppVersion.display)] [spotread \(arguments.joined(separator: " "))]\n")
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

// MARK: - Controller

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

/// Finds the app, if any, that a running spotread belongs to.
enum SpotreadOwner {
    /// The name of another open app that started spotread; nil if it was left behind or runs in Terminal.
    static func appName() -> String? {
        parents(psOutput: output("/bin/ps", ["-axo", "ppid=,comm="])).lazy
            .filter { $0 != getpid() }
            .compactMap { NSRunningApplication(processIdentifier: $0)?.localizedName }.first
    }

    /// Parent process IDs of the spotreads in `ps -axo ppid=,comm=` output.
    static func parents(psOutput: String) -> [pid_t] {
        psOutput.split(separator: "\n").compactMap { line in
            let f = line.drop(while: { $0 == " " }).split(separator: " ", maxSplits: 1)
            guard f.count == 2, (String(f[1]).trimmingCharacters(in: .whitespaces) as NSString).lastPathComponent == "spotread" else { return nil }
            return pid_t(f[0])
        }
    }
    private static func output(_ tool: String, _ args: [String]) -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

/// The instructions and errors that depend on what is being measured.
struct ReadingText { let calibrate, ready, readFailed, wrongPosition: String }

/// Runs one spotread session. Each app subclasses it and overrides the hooks.
class SpotreadController: ObservableObject {
    @Published var state: DeviceState = .stopped
    @Published var lastCalibrated: Date?
    @Published var lastMessage = ""
    private var session: SpotreadSession?
    private var splitter = LineSplitter()
    private var recentLines: [String] = []
    private var usbErrors = 0
    private var usbLost = false
    private var noInstrument = false
    private var watchdog: DispatchWorkItem?

    // MARK: what each app supplies

    var text: ReadingText { fatalError("override") }
    /// Clears any half-read result and returns spotread's arguments.
    func beginSession() -> [String] { fatalError("override") }
    func take(line: String) {}
    /// Called at the reading prompt. Returns true if a reading was pending (stored, or reported as incomplete).
    func finishReading() -> Bool { false }
    func discardReading() {}
    func calibrationCompleted() { if lastMessage.hasPrefix("Calibrat") || lastMessage.hasPrefix("That reading") { lastMessage = "" } }
    /// A specific reason spotread exited, if the app knows one.
    func exitMessage() -> String? { nil }
    /// Writes anything still waiting to be saved; called when quitting.
    func flushPendingSave() {}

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
            state = .quarantined(SpotreadLocator.quarantineTarget(path))
            return
        }
        if NSWorkspace.shared.runningApplications.contains(where: { $0.localizedName == "i1Profiler" }) {
            state = .busy("i1Profiler has the i1Pro 3. Quit i1Profiler, then click Retry.")
            return
        }
        if runQuiet("/usr/bin/pgrep", ["-x", "spotread"]) == 0 {
            // Another measuring app's spotread is not a stray: stopping it would end that app's session.
            state = SpotreadOwner.appName().map { .busy("\($0) is using the i1Pro 3. Quit \($0), then click Retry.") } ?? .stray
            return
        }
        if runQuiet("/usr/bin/pgrep", ["-f", "i1Pro3 -plugin"]) == 0 {
            state = .busy("X-Rite's device service is holding the i1Pro 3. Open i1Profiler, quit it, then click Retry.")
            return
        }

        splitter = LineSplitter(); recentLines = []
        usbErrors = 0; usbLost = false; noInstrument = false
        let arguments = beginSession()
        state = .starting
        let s = SpotreadSession()
        s.onText = { [weak self] in self?.handle(text: $0) }
        s.onExit = { [weak self] st, re in self?.sessionEnded(status: st, reason: re) }
        do {
            try s.start(path: path, arguments: arguments)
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

    /// Clears macOS's downloaded-from-the-internet mark from ArgyllCMS, at the user's click.
    func allowArgyll(_ target: String) {
        let arguments = SpotreadLocator.clearQuarantineArguments(target)
        let status = runQuiet("/usr/bin/xattr", arguments)
        if status != 0 {
            state = .failed("Could not clear the mark on \(target). In Terminal, run:\nxattr \(arguments[0]) com.apple.quarantine \"\(target)\"\nthen click Restart.")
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
        if SpotreadOwner.appName() != nil { start(); return }    // an app started one since: start() says which
        runQuiet("/usr/bin/pkill", ["-x", "spotread"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.start() }
    }

    func shutdown() {
        cancelWatchdog()
        flushPendingSave()   // don't lose a label typed just before quitting
        session?.stopNow()
    }

    private func sessionEnded(status: Int32, reason: Process.TerminationReason) {
        cancelWatchdog()
        let wasStopping = session?.stopping ?? false
        session = nil
        if let rest = splitter.remainder() { recentLines.append(rest) }
        if usbLost { state = .failed(Self.usbLostMessage); return }
        if wasStopping { state = .stopped; return }
        if noInstrument { state = .failed(SpotreadNotice.noInstrumentMessage); return }
        if let m = exitMessage() { state = .failed(m); return }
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
        if recentLines.count > 8 { recentLines.removeFirst(recentLines.count - 8) }
        take(line: line)
        if SpotreadNotice.isWrongPosition(line) { lastMessage = text.wrongPosition }
        if line.contains("Calibration complete") {
            lastCalibrated = Date()
            calibrationCompleted()
        }
    }

    private func handle(prompt: PromptKind) {
        if session?.stopping == true { return }
        switch prompt {
        case .calibrate:
            discardReading()
            if state == .reading { lastMessage = "That reading did not happen. Calibrate, then read again." }
            cancelWatchdog()
            state = .needsCalibration
        case .read:
            cancelWatchdog()
            if !finishReading(), lastMessage.hasPrefix("That reading failed") {
                lastMessage = "Ready. Read again."
            }
            state = .ready
        case .retry:
            discardReading()
            cancelWatchdog()
            if state == .calibrating {
                lastMessage = "Calibration failed. Put the i1Pro 3 flat on its white tile and click Calibrate."
                state = .needsCalibration
            } else {
                lastMessage = text.readFailed
                state = .retry
            }
        }
    }
}

// MARK: - Shared views

struct StatusBar: View {
    @ObservedObject var m: SpotreadController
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
        case .needsCalibration: return m.text.calibrate
        case .calibrating: return "Calibrating…"
        case .ready: return "Ready" + (m.lastCalibrated.map { " · calibrated \(t.string(from: $0))" } ?? "")
            + m.text.ready
        case .reading: return "Reading…"
        case .retry: return "Waiting to retry the failed reading. Click Read, or Restart to recalibrate."
        case .busy(let s): return s
        case .stray: return "Another spotread is already running and may hold the i1Pro 3. Stopping it also stops any spotread open in Terminal."
        case .failed(let s): return s
        case .noSpotread: return "ArgyllCMS not found. Install it with Homebrew (brew install argyll-cms) and click Restart. Downloaded it from argyllcms.com? Click Choose spotread… and pick bin/spotread in the Argyll_V… folder."
        case .quarantined(let f): return "macOS is blocking ArgyllCMS because it was downloaded from the web. Click Allow ArgyllCMS to clear the download mark from \(f)\(SpotreadLocator.isArgyllFolder(f) ? " and everything in it" : "")."
        case .stopped: return "spotread is not running."
        }
    }
}

/// The spotread rows of an app's Settings window.
struct SpotreadSettings: View {
    @ObservedObject var m: SpotreadController
    var body: some View {
        LabeledContent("spotread") {
            Text(m.spotreadPath ?? "not found").font(.caption).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button("Choose…") { m.chooseSpotread() }
            Button("Find automatically") { m.findSpotreadAutomatically() }
        }
        Text("\(AppVersion.name) looks for ArgyllCMS from Homebrew, MacPorts, or an Argyll_V… folder downloaded from argyllcms.com. Choose spotread yourself if it is somewhere else.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Asks about unsaved readings before quitting. True if the app may quit.
/// `save` returns true only once everything is written.
func mayQuit(unsaved n: Int, save: () -> Bool) -> Bool {
    guard n > 0 else { return true }
    let a = NSAlert()
    a.messageText = "\(n) reading\(n == 1 ? "" : "s") not saved"
    a.informativeText = "Save them to a CSV file before quitting?"
    a.addButton(withTitle: "Save as CSV…")
    a.addButton(withTitle: "Quit without saving")
    a.addButton(withTitle: "Cancel")
    switch a.runModal() {
    case .alertFirstButtonReturn: return save()
    case .alertSecondButtonReturn: return true
    default: return false
    }
}
