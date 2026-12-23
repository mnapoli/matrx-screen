import Foundation

/// The limits of the Claude subscription, as shown by the /usage command of Claude Code. They count the use of the app
/// and of the website too. Asking for them uses no tokens.
final class ClaudeLimits {
    struct Limit {
        var percent = 0
        var reset: Date?

        var minutesLeft: Int {
            reset.map { min(65535, max(0, Int($0.timeIntervalSinceNow / 60))) } ?? 0
        }
    }

    private(set) var limits: (session: Limit, week: Limit)?
    private var timer: Timer?
    private var running = false

    func start() {
        guard timer == nil else { return }
        update()
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.update() }
        timer?.tolerance = 30
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private var lastState = ""

    private func state(_ text: String) {
        if text != lastState {
            lastState = text
            log("claude: \(text)")
        }
    }

    private static func findCommand() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    private func update() {
        guard !running else { return }
        guard let command = Self.findCommand() else {
            state("Claude Code is not installed")
            return
        }
        running = true
        DispatchQueue.global(qos: .utility).async {
            let text = Self.run(command)
            DispatchQueue.main.async {
                self.running = false
                // Without an answer (no network, not signed in), the last values stay
                if let limits = text.flatMap({ Self.parse($0) }) {
                    self.limits = limits
                    self.state("limits received")
                } else {
                    self.state("no limits in the answer, is Claude Code signed in? (claude auth login)")
                }
            }
        }
    }

    private static func run(_ command: URL) -> String? {
        let process = Process(), output = Pipe()
        process.executableURL = command
        process.arguments = ["-p", "/usage", "--no-session-persistence", "--safe-mode"]
        process.currentDirectoryURL = supportFolder()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let timeout = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timeout)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        return String(decoding: data, as: UTF8.self)
    }

    /// "Current session: 12% used · resets 3:30pm (Europe/Paris)"
    /// "Current week (all models): 60% used · resets Dec 24 at 4pm (Europe/Paris)"
    /// The session line is missing when no session is open.
    static func parse(_ text: String, now: Date = Date()) -> (session: Limit, week: Limit)? {
        guard let week = limit("Current week (all models)", in: text, now) else { return nil }
        return (limit("Current session", in: text, now) ?? Limit(), week)
    }

    private static func limit(_ name: String, in text: String, _ now: Date) -> Limit? {
        guard let line = text.split(separator: "\n").map(String.init).first(where: { $0.hasPrefix(name + ":") }),
              let percent = line.firstMatch(of: /(\d+)% used/).flatMap({ Int($0.1) })
        else { return nil }
        var limit = Limit(percent: min(100, percent))

        if let match = line.firstMatch(of: /resets (?:([A-Z][a-z]{2}) (\d+)(?: at |, ))?(\d+)(?::(\d+))?(am|pm)/) {
            let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
            var parts = DateComponents()
            parts.hour = Int(match.3)! % 12 + (match.5 == "pm" ? 12 : 0)
            parts.minute = match.4.flatMap { Int($0) } ?? 0
            if let month = match.1, let day = match.2 {
                parts.month = months.firstIndex(of: String(month)).map { $0 + 1 }
                parts.day = Int(day)
            }
            // The next time the clock and the calendar show this
            limit.reset = Calendar(identifier: .gregorian).nextDate(after: now.addingTimeInterval(-60), matching: parts, matchingPolicy: .nextTime)
        }
        return limit
    }
}

func supportFolder() -> URL {
    let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/matrx-screen")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}
