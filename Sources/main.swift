import AppKit
import ServiceManagement
import SwiftUI

/// Status-bar item whose menu hosts the SwiftUI panel, so it gets the exact system menu chrome.
final class StatusBarController: NSObject, NSMenuDelegate {
    private let engine: Engine
    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private let panelItem = NSMenuItem()
    private var isMenuOpen = false
    /// App that was frontmost before the menu activated us; focus goes back to it on close.
    private var previousApp: NSRunningApplication?

    init(engine: Engine) {
        self.engine = engine
    }

    static let icon: NSImage = {
        // Monochrome, sized to match other status icons (same as the other apps).
        let config = NSImage.SymbolConfiguration(pointSize: 14.75, weight: .medium, scale: .medium)
            .applying(.preferringMonochrome())
        let image = NSImage(systemSymbolName: "figure.socialdance", accessibilityDescription: "AudioFocus")?
            .withSymbolConfiguration(config) ?? NSImage()
        image.isTemplate = true
        return image
    }()

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = Self.icon
        item.button?.appearsDisabled = !engine.enabled  // dimmed while turned off
        statusItem = item

        menu.addItem(panelItem)
        menu.addItem(NSMenuItem(title: "Quit AudioFocus", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self
        // The menu is attached on click so the app can activate before menu tracking starts.
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
    }

    @objc private func statusItemClicked() {
        guard let item = statusItem else { return }
        // Activate while the menu is open so the switch draws in its active state.
        if !NSApp.isActive {
            previousApp = NSWorkspace.shared.frontmostApplication
            NSApp.activate(ignoringOtherApps: true)
        }
        item.menu = menu
        item.button?.performClick(nil)  // blocks until the menu closes
        item.menu = nil
    }

    private func setEnabled(_ on: Bool) {
        engine.enabled = on
        statusItem?.button?.appearsDisabled = !on
        Log.write(on ? "enabled" : "disabled")
    }

    // MARK: NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard panelItem.view == nil else { return }
        let view = NSHostingView(rootView: MainPanel(engine: engine) { [weak self] in self?.setEnabled($0) })
        view.frame.size = view.fittingSize
        panelItem.view = view
    }

    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
    }

    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, !self.isMenuOpen else { return }
            let previous = self.previousApp
            self.previousApp = nil
            guard let previous, !previous.isTerminated, NSApp.isActive else { return }
            NSApp.yieldActivation(to: previous)
            previous.activate()
        }
        // The panel's view graph lives only while the menu is open.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isMenuOpen else { return }
            self.panelItem.view = nil
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let bridge = HelperBridge()
    private let browser = BrowserBridge()
    private lazy var engine = Engine(bridge: bridge, browser: browser)
    private var mediaRemotePlayers: [Player] = []
    private var nowPlayingPID: Int32 = 0
    private lazy var statusBar = StatusBarController(engine: engine)
    private let keys = MediaKeyTap()
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        Log.trim()
        Log.write("AudioFocus started")

        statusBar.install()
        setUpLoginItemOnce()
        bridge.onPlayers = { [weak self] players, pid in
            self?.mediaRemotePlayers = players
            self?.nowPlayingPID = pid
            self?.updatePlayers()
        }
        bridge.start()
        browser.onChange = { [weak self] in self?.updatePlayers() }
        browser.start()

        keys.shouldHandle = { [weak self] in self?.engine.enabled ?? false }
        keys.onKey = { [weak self] in self?.engine.mediaKey($0) }
        keys.onOption = { [weak self] in self?.engine.optionChanged(held: $0) }
        // Media keys need Accessibility access: ask for it at launch if it's missing.
        if !keys.start() { MediaKeyTap.requestAccess() }

        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.engine.refreshGroup(Date())
            if !self.keys.isActive { self.keys.start() }  // picks up access granted later
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        bridge.stop()
    }

    /// While the extension is connected, the browser's tabs stand in for the
    /// browser's single MediaRemote player.
    private func updatePlayers() {
        let hidden = browser.hiddenBundleIDs
        let apps = mediaRemotePlayers.filter { !hidden.contains($0.appID) }
        engine.update(apps + browser.tabs, nowPlayingPID: nowPlayingPID)
    }

    /// First launch from /Applications: start at login (as the MonitorControl and Ambilight apps do).
    /// Done once, so turning it off in System Settings → General → Login Items sticks.
    private func setUpLoginItemOnce() {
        let key = "didSetUpLoginItem"
        guard !UserDefaults.standard.bool(forKey: key), Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        do {
            try SMAppService.mainApp.register()
            Log.write("login item registered")
        } catch {
            Log.write("login item: \(error.localizedDescription)")
        }
        UserDefaults.standard.set(true, forKey: key)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
