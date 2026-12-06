import AppKit

/// One media player: an app in the Now Playing widget (from MediaRemote), or a
/// browser tab with audible media (from the browser extension).
struct Player {
    enum Source { case mediaRemote, browserTab(Int) }

    let pid: Int32
    let bid: String
    let parent: String?
    let state: Int  // 1 playing, 2 paused, 3 stopped, 0 unknown
    let title: String
    let duration: Double
    let elapsed: Double
    let cmds: Set<Int>
    var source = Source.mediaRemote
    /// Played to the end (reported by the browser extension).
    var ended = false

    var key: String { "\(bid)#\(pid)" }
    var isPlaying: Bool { state == 1 }
    var appID: String { parent ?? bid }
    var tabID: Int? { if case .browserTab(let id) = source { id } else { nil } }
    var name: String {
        if tabID != nil { return title.isEmpty ? "browser tab" : title }
        return NSRunningApplication(processIdentifier: pid)?.localizedName ?? appID
    }

    init(tab id: Int, host: String, playing: Bool, ended: Bool, browser: String?) {
        pid = 0
        bid = "tab\(id)"
        parent = browser
        state = playing ? 1 : 2
        title = host
        duration = 0
        elapsed = 0
        cmds = []
        source = .browserTab(id)
        self.ended = ended
    }

    init?(_ d: [String: Any]) {
        guard let pid = d["pid"] as? Int, let bid = d["bid"] as? String else { return nil }
        self.pid = Int32(pid)
        self.bid = bid
        parent = d["parent"] as? String
        state = d["state"] as? Int ?? 0
        title = d["title"] as? String ?? ""
        duration = d["duration"] as? Double ?? 0
        elapsed = d["elapsed"] as? Double ?? 0
        cmds = Set(d["cmds"] as? [Int] ?? [])
    }
}

/// MediaRemote command ids.
enum MRCommand: Int {
    case play = 0, pause = 1, toggle = 2, next = 4, previous = 5
}

/// Runs the perl-hosted MediaRemote helper and talks to it over pipes.
final class HelperBridge {
    /// Players and the pid of the app macOS elected as "now playing".
    var onPlayers: (([Player], Int32) -> Void)?

    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var stopping = false
    private var failures = 0

    func start() {
        guard let res = Bundle.main.resourceURL else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [
            res.appendingPathComponent("mrhelper.pl").path,
            res.appendingPathComponent("MRHelper.dylib").path,
        ]
        let out = Pipe(), inp = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardInput = inp
        p.standardError = err

        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.consume(data) }
        }
        err.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            if let s = String(data: data, encoding: .utf8) { Log.write("helper: \(s.trimmingCharacters(in: .newlines))") }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async { self?.terminated(status: proc.terminationStatus) }
        }
        do {
            try p.run()
            process = p
            input = inp.fileHandleForWriting
            Log.write("helper started (pid \(p.processIdentifier))")
        } catch {
            Log.write("helper failed to start: \(error)")
        }
    }

    func stop() {
        stopping = true
        try? input?.close()
        process?.terminate()
    }

    /// Sends a command to the app macOS elected as "now playing". MediaRemote
    /// has a per-player variant, but on macOS 26 it also lands on that app.
    func sendToCurrent(_ command: MRCommand) {
        write("current \(command.rawValue)\n")
    }

    private func write(_ line: String) {
        guard let input, let data = line.data(using: .utf8) else { return }
        try? input.write(contentsOf: data)
    }

    private func terminated(status: Int32) {
        process = nil
        input = nil
        buffer.removeAll()
        guard !stopping else { return }
        failures += 1
        let delay = min(60.0, 2.0 * Double(failures))
        Log.write("helper exited (\(status)), restarting in \(Int(delay)) s")
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.start() }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            guard
                let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                let list = obj["players"] as? [[String: Any]]
            else { continue }
            failures = 0
            let nowPID = Int32(obj["nowPlayingPID"] as? Int ?? 0)
            onPlayers?(list.compactMap(Player.init), nowPID)
        }
    }
}
