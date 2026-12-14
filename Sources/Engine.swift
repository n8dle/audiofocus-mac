import AppKit

/// The audio-focus rules.
///
/// - Something starts playing while others play: the others are paused and
///   remembered as an "interruption".
/// - The interrupting sound ends or is closed within the resume window (5 min
///   by default, set in the menu): the paused ones resume after a short grace
///   period (so the next voice message in a row doesn't let music slip in).
/// - The interrupting sound is paused: the same, unless "Resume when paused" is
///   off; then they resume only if it gets closed within the window. If the
///   interrupter plays again later, that's a new interruption.
/// - The interrupting sound ran longer than the window: the user moved on.
/// - The user resumes something we paused, or holds ⌥ while starting playback:
///   both keep playing.
final class Engine {
    final class Interruption {
        let interrupter: String
        var paused: [String]
        let start: Date
        var pendingResume: DispatchWorkItem?
        /// Paused by the user while "Resume when paused" is off: resume only if it gets closed.
        var userPaused = false

        init(interrupter: String, paused: [String], start: Date) {
            self.interrupter = interrupter
            self.paused = paused
            self.start = start
        }
    }

    enum MediaKey { case playPause, next, previous }

    /// How long an interruption may last and still resume what it paused, in
    /// minutes (1...60); nil = always.
    var resumeMinutes: Int? = {
        let m = UserDefaults.standard.object(forKey: "resumeMinutes") as? Int ?? 5
        return m == 0 ? nil : m
    }() {
        didSet { UserDefaults.standard.set(resumeMinutes ?? 0, forKey: "resumeMinutes") }
    }
    /// Pausing the interrupting sound counts as its end.
    var resumeWhenPaused = UserDefaults.standard.object(forKey: "resumeWhenPaused") as? Bool ?? true {
        didSet { UserDefaults.standard.set(resumeWhenPaused, forKey: "resumeWhenPaused") }
    }
    var resumeWindow: TimeInterval { resumeMinutes.map { TimeInterval($0 * 60) } ?? .infinity }
    let accidentalPlay: TimeInterval = 3
    let resumeGrace: TimeInterval = 0.4
    /// Longer wait after a pause than after an end: the user may just be seeking or toggling.
    let pausedGrace: TimeInterval = 1.0
    let optionWindow: TimeInterval = 2
    /// Apps that play short messages: pausing one means "done listening".
    static let messageApps: Set<String> = ["com.tdesktop.Telegram", "ru.keepcoder.Telegram"]

    var enabled = UserDefaults.standard.object(forKey: "enabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "enabled")
            guard !enabled else { return }
            records.forEach { $0.pendingResume?.cancel() }
            records.removeAll()
        }
    }

    private let bridge: HelperBridge
    private let browser: BrowserBridge
    private(set) var players: [String: Player] = [:]
    private var nowPlayingPID: Int32 = 0
    private(set) var records: [Interruption] = []
    private var started = false
    private var playStart: [String: Date] = [:]
    private var expected: [String: (playing: Bool, until: Date)] = [:]
    /// What the play/pause key resumes when nothing is playing.
    private var lastGroup: [String] = []
    private var optionHeld = false
    private var optionReleased = Date.distantPast
    /// What a media key just did, so quick repeated presses alternate even
    /// before MediaRemote reports the new state.
    private var keyOverride: (keys: [String], playing: Bool, until: Date)?
    /// Players that kept playing after our pause (e.g. a live stream): left alone until they stop.
    private var unpausable: Set<String> = []

    init(bridge: HelperBridge, browser: BrowserBridge) {
        self.bridge = bridge
        self.browser = browser
    }

    // MARK: State updates

    func update(_ list: [Player], nowPlayingPID: Int32) {
        let now = Date()
        self.nowPlayingPID = nowPlayingPID
        let old = players
        players = Dictionary(list.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        expected = expected.filter { $0.value.until > now }

        guard started else {
            // First snapshot: whatever plays now is the starting point, not an event.
            started = true
            for p in list where p.isPlaying { playStart[p.key] = now }
            refreshGroup(now)
            return
        }

        for (key, p) in old where p.isPlaying && players[key]?.isPlaying != true {
            playStart[key] = nil
            unpausable.remove(key)
            onStop(key, before: p, after: players[key], now: now)
        }
        for (key, p) in players where p.isPlaying && old[key]?.isPlaying != true {
            onStart(p, now: now)
        }
        for key in old.keys where players[key] == nil {
            forgetPaused(key)
            // A paused interrupter got closed: the interruption is over.
            if let r = records.first(where: { $0.interrupter == key && $0.userPaused }) {
                Log.write("\(old[key]?.name ?? key) closed → resuming")
                resume(r)
            }
        }
        refreshGroup(now)
    }

    private func onStart(_ p: Player, now: Date) {
        let key = p.key
        playStart[key] = now
        if consumeExpectation(key, playing: true) { return }
        guard enabled else { return }

        // The user resumed something we had paused: play together.
        if let r = records.first(where: { $0.paused.contains(key) }) {
            r.paused.removeAll { $0 == key }
            Log.write("\(p.name) resumed by user while \(name(r.interrupter)) plays → playing together")
            if r.paused.isEmpty { drop(r) }
            return
        }
        // The interrupter is back within the grace period (e.g. the next voice message).
        if let r = records.first(where: { $0.interrupter == key && $0.pendingResume != nil }) {
            r.pendingResume?.cancel()
            r.pendingResume = nil
            Log.write("\(p.name) continued → keep waiting")
            return
        }
        // The user unpaused the interrupter: it is the interruption again.
        if let r = records.first(where: { $0.interrupter == key && $0.userPaused }) {
            r.userPaused = false
            Log.write("\(p.name) unpaused → \(r.paused.map(name).joined(separator: ", ")) still waiting")
            return
        }
        if optionHeld || now.timeIntervalSince(optionReleased) < optionWindow {
            Log.write("\(p.name) started with ⌥ → playing together")
            return
        }

        // Something else started while an earlier interruption was about to resume
        // or was paused: the new sound takes over those paused players too.
        var paused: [String] = []
        let carried = records.filter { $0.pendingResume != nil || $0.userPaused }
        for r in carried {
            r.pendingResume?.cancel()
            paused += r.paused
        }
        records.removeAll { r in carried.contains { $0 === r } }

        for other in players.values where other.isPlaying && other.key != key && !unpausable.contains(other.key) {
            if pause(other) {
                expect(other.key, playing: false)
                paused.append(other.key)
                verifyPaused(other.key)
            }
        }
        guard !paused.isEmpty else { return }
        records.append(Interruption(interrupter: key, paused: paused, start: now))
        let taken = carried.flatMap(\.paused)
        let fresh = paused.filter { !taken.contains($0) }
        var parts: [String] = []
        if !fresh.isEmpty { parts.append("paused \(fresh.map(name).joined(separator: ", "))") }
        if !taken.isEmpty { parts.append("took over waiting \(taken.map(name).joined(separator: ", "))") }
        Log.write("\(p.name) started → \(parts.joined(separator: "; "))")
    }

    private func onStop(_ key: String, before: Player, after: Player?, now: Date) {
        if consumeExpectation(key, playing: false) { return }
        guard let r = records.first(where: { $0.interrupter == key && $0.pendingResume == nil && !$0.userPaused })
        else { return }

        let ran = now.timeIntervalSince(r.start)
        let ref = after ?? before
        let ended = after == nil || (ref.duration > 0 && ref.elapsed >= ref.duration - 2)
            || ref.ended || Engine.messageApps.contains(before.appID)
        let who = before.name

        if ran <= resumeWindow && (ended || resumeWhenPaused || ran < accidentalPlay) {
            Log.write("\(who) \(ended ? "ended" : "paused") after \(Int(ran)) s → resuming soon")
            let item = DispatchWorkItem { [weak self, weak r] in
                guard let self, let r else { return }
                self.resume(r)
            }
            r.pendingResume = item
            DispatchQueue.main.asyncAfter(deadline: .now() + (ended ? resumeGrace : pausedGrace), execute: item)
        } else if ran <= resumeWindow {
            r.userPaused = true
            Log.write("\(who) paused by user → \(r.paused.map(name).joined(separator: ", ")) resumes only if \(who) is closed")
            let left = resumeWindow - ran
            guard left.isFinite else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + left) { [weak self, weak r] in
                guard let self, let r, r.userPaused, self.records.contains(where: { $0 === r }) else { return }
                Log.write("\(self.name(r.interrupter)) stayed paused → giving up")
                self.drop(r)
            }
        } else {
            Log.write("\(who) played longer than \(resumeMinutes ?? 0) min → not resuming \(r.paused.map(name).joined(separator: ", "))")
            drop(r)
        }
    }

    private func resume(_ r: Interruption) {
        r.pendingResume = nil
        records.removeAll { $0 === r }
        for key in r.paused {
            guard let p = players[key], !p.isPlaying else { continue }
            expect(key, playing: true)
            if play(p) { Log.write("resumed \(p.name)") }
        }
    }

    private func drop(_ r: Interruption) {
        r.pendingResume?.cancel()
        records.removeAll { $0 === r }
    }

    private func forgetPaused(_ key: String) {
        for r in records { r.paused.removeAll { $0 == key } }
        for r in records where r.paused.isEmpty { drop(r) }
    }

    /// If a player ignored our pause, stop treating it as paused by us.
    private func verifyPaused(_ key: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.players[key]?.isPlaying == true else { return }
            guard self.records.contains(where: { $0.paused.contains(key) }) else { return }
            Log.write("\(self.name(key)) did not pause → leaving it alone while it plays")
            self.unpausable.insert(key)
            self.forgetPaused(key)
        }
    }

    // MARK: Media keys

    func optionChanged(held: Bool) {
        if optionHeld && !held { optionReleased = Date() }
        optionHeld = held
    }

    func mediaKey(_ key: MediaKey) {
        let now = Date()
        if let o = keyOverride, o.until < now { keyOverride = nil }
        let isPlaying: (Player) -> Bool = { p in
            if let o = self.keyOverride, o.keys.contains(p.key) { return o.playing }
            return p.isPlaying
        }
        // Something we can't pause doesn't count: the key should still resume the music.
        let playing = players.values.filter { isPlaying($0) && !unpausable.contains($0.key) }.sorted { start($0) < start($1) }
        switch key {
        case .playPause:
            if !playing.isEmpty {
                lastGroup = playing.map(\.key)
                keyOverride = (lastGroup, false, now.addingTimeInterval(1.5))
                Log.write("key: pause \(playing.map(\.name).joined(separator: ", "))")
                // The pause key means silence: whatever these interrupted stays paused.
                let group = Set(lastGroup)
                for r in records.filter({ group.contains($0.interrupter) }) { drop(r) }
                // If none of them can be reached, fall back to what macOS would do.
                let paused = playing.filter { pause($0) }
                if paused.isEmpty { bridge.sendToCurrent(.toggle) }
            } else {
                let group = lastGroup.compactMap { players[$0] }
                guard !group.isEmpty else {
                    Log.write("key: nothing known → now playing app")
                    bridge.sendToCurrent(.toggle)
                    return
                }
                Log.write("key: play \(group.map(\.name).joined(separator: ", "))")
                keyOverride = (group.map(\.key), true, now.addingTimeInterval(1.5))
                var resumed = false
                for p in group {
                    expect(p.key, playing: true)
                    if play(p) { resumed = true }
                }
                if !resumed { bridge.sendToCurrent(.toggle) }
            }
        case .next, .previous:
            let target = playing.last ?? lastGroup.last.flatMap { players[$0] }
            let command: MRCommand = key == .next ? .next : .previous
            if let target, AppleScriptPlayer.handles(target.appID) {
                AppleScriptPlayer.run(target.appID, key == .next ? "next track" : "previous track")
            } else {
                bridge.sendToCurrent(command)
            }
        }
    }

    // MARK: Helpers

    func refreshGroup(_ now: Date) {
        let stable = players.values
            // Unpausable players (a live stream) would otherwise push the music out of the
            // group the play key resumes.
            .filter { $0.isPlaying && !unpausable.contains($0.key) && now.timeIntervalSince(start($0)) >= accidentalPlay }
            .sorted { start($0) < start($1) }
        if !stable.isEmpty { lastGroup = stable.map(\.key) }
    }

    func name(_ key: String) -> String { players[key]?.name ?? String(key.split(separator: "#").first ?? "") }

    private func start(_ p: Player) -> Date { playStart[p.key] ?? .distantPast }

    private func expect(_ key: String, playing: Bool) {
        expected[key] = (playing, Date().addingTimeInterval(4))
    }

    private func consumeExpectation(_ key: String, playing: Bool) -> Bool {
        guard let e = expected[key], e.playing == playing, e.until > Date() else { return false }
        expected[key] = nil
        return true
    }

    /// MediaRemote delivers commands only to the "now playing" app; anything
    /// aimed elsewhere would hit that app instead. Other players are reachable
    /// only through AppleScript or the browser extension.
    private func reachable(_ p: Player) -> Bool {
        if p.tabID != nil || AppleScriptPlayer.handles(p.appID) || p.pid == nowPlayingPID { return true }
        Log.write("can't control \(p.name): macOS only accepts commands for the now playing app")
        return false
    }

    @discardableResult
    private func pause(_ p: Player) -> Bool {
        guard reachable(p) else { return false }
        if let tab = p.tabID {
            browser.send("pause", tab: tab)
        } else if AppleScriptPlayer.handles(p.appID) {
            AppleScriptPlayer.run(p.appID, "pause")
        } else {
            bridge.sendToCurrent(p.cmds.contains(MRCommand.pause.rawValue) ? .pause : .toggle)
        }
        return true
    }

    @discardableResult
    private func play(_ p: Player) -> Bool {
        guard reachable(p) else { return false }
        if let tab = p.tabID {
            browser.send("play", tab: tab)
        } else if AppleScriptPlayer.handles(p.appID) {
            AppleScriptPlayer.run(p.appID, "play")
        } else {
            let canPlay = p.cmds.contains(MRCommand.play.rawValue) || !p.cmds.contains(MRCommand.toggle.rawValue)
            bridge.sendToCurrent(canPlay ? .play : .toggle)
        }
        return true
    }
}

/// Players that ignore per-player MediaRemote commands when they are not the
/// now playing app, so they are driven through AppleScript instead.
enum AppleScriptPlayer {
    static let bundleIDs: Set<String> = ["com.spotify.client", "com.apple.Music"]

    static func handles(_ bundleID: String) -> Bool { bundleIDs.contains(bundleID) }

    static func run(_ bundleID: String, _ verb: String) {
        var error: NSDictionary?
        NSAppleScript(source: "tell application id \"\(bundleID)\" to \(verb)")?.executeAndReturnError(&error)
        if let error { Log.write("AppleScript \(bundleID) \(verb) failed: \(error)") }
    }
}
