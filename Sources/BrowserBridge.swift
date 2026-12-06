import AppKit
import Network

/// Local WebSocket server (127.0.0.1 only) for the AudioFocus browser extension.
/// The extension reports which tabs play audible media; we send it pause/play
/// commands for a tab. Only browser extensions may connect: web pages can open
/// WebSockets to localhost too, but they can't fake a moz-extension:// origin.
final class BrowserBridge {
    static let port: NWEndpoint.Port = 47811
    /// Gecko browsers the extension runs in. Zen calls itself "Firefox" in
    /// runtime.getBrowserInfo, so the name can't tell them apart.
    static let bundleIDs = ["app.zen-browser.zen", "org.mozilla.firefox"]

    var onChange: (() -> Void)?
    /// Tabs with media, as players (none while the extension's switch is off).
    var tabs: [Player] { enabled ? allTabs : [] }
    private var allTabs: [Player] = []
    /// The extension's toolbar switch. Off: the browser is ignored altogether.
    private var enabled = true
    /// While connected, the browsers whose own MediaRemote player is replaced by the tabs.
    var hiddenBundleIDs: Set<String> { connected ? Set(Self.bundleIDs) : [] }
    private var connected = false
    /// The running browser the tabs belong to.
    private var browserBundleID: String?

    private var listener: NWListener?
    private var connection: NWConnection?

    func start() {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.setClientRequestHandler(.main) { _, headers in
            let origin = headers.first { $0.name.lowercased() == "origin" }?.value ?? ""
            let allowed = origin.hasPrefix("moz-extension://")
            if !allowed { Log.write("browser: refused connection from \(origin.isEmpty ? "unknown origin" : origin)") }
            return NWProtocolWebSocket.Response(status: allowed ? .accept : .reject, subprotocol: nil, additionalHeaders: nil)
        }
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: Self.port)
        params.allowLocalEndpointReuse = true

        do {
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { [weak self] state in
                guard case .failed(let error) = state else { return }
                Log.write("browser: listener failed (\(error)), retrying")
                self?.listener?.cancel()
                self?.listener = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.start() }
            }
            l.start(queue: .main)
            listener = l
        } catch {
            Log.write("browser: can't listen on port \(Self.port): \(error)")
        }
    }

    func send(_ command: String, tab id: Int) {
        guard let connection, let data = try? JSONSerialization.data(withJSONObject: ["type": command, "tab": id])
        else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "command", metadata: [meta])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
    }

    private func accept(_ c: NWConnection) {
        connection?.cancel()  // one browser at a time; the newest wins
        connection = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c else { return }
            switch state {
            case .failed, .cancelled: self.dropped(c)
            default: break
            }
        }
        c.start(queue: .main)
        receive(on: c)
    }

    private func receive(on c: NWConnection) {
        c.receiveMessage { [weak self, weak c] data, context, _, error in
            guard let self, let c else { return }
            let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if error != nil || meta?.opcode == .close {
                c.cancel()
                return
            }
            if let data, !data.isEmpty { self.handle(data) }
            self.receive(on: c)
        }
    }

    private func dropped(_ c: NWConnection) {
        guard c === connection else { return }
        connection = nil
        if connected { Log.write("browser: disconnected") }
        connected = false
        browserBundleID = nil
        allTabs = []
        onChange?()
    }

    private func handle(_ data: Data) {
        guard let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        switch msg["type"] as? String {
        case "hello":
            connected = true
            browserBundleID = Self.bundleIDs.first { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
            enabled = msg["enabled"] as? Bool ?? true
            Log.write("browser: \(browserBundleID ?? "?") connected\(enabled ? "" : " (switched off)")")
        case "enabled":
            let on = msg["enabled"] as? Bool ?? true
            guard on != enabled else { return }
            enabled = on
            Log.write("browser: extension switched \(on ? "on" : "off")")
            onChange?()
        case "tabs":
            let list = msg["tabs"] as? [[String: Any]] ?? []
            allTabs = list.compactMap { t in
                guard let id = t["id"] as? Int else { return nil }
                return Player(tab: id, host: t["host"] as? String ?? "", playing: t["playing"] as? Bool ?? false,
                              ended: t["ended"] as? Bool ?? false, browser: browserBundleID)
            }
            onChange?()
        default:
            break
        }
    }
}
