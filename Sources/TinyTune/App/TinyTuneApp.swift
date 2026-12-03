import AppKit
import Observation
import SwiftUI

@main
struct TinyTuneApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    // The menu bar item and popover are managed by AppDelegate (AppKit), so the
    // SwiftUI view tree only exists while the popover is open.
    var body: some Scene {
        Settings { EmptyView() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private let statusContent = StatusBarContentView()
    /// Created on open and released on close, so its window (and backing
    /// surfaces) don't stay in memory while hidden.
    private var popover: NSPopover?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // No Dock icon even when run outside an .app bundle (swift run).
        NSApp.setActivationPolicy(.accessory)

        // Keep cached artwork small: 4 MB in memory, 30 MB on disk.
        URLCache.shared = URLCache(memoryCapacity: 4 * 1024 * 1024, diskCapacity: 30 * 1024 * 1024)

        installSignalHandlers()

        statusItem = NSStatusBar.system.statusItem(withLength: statusContent.preferredWidth)
        if let button = statusItem.button {
            button.setAccessibilityTitle("TinyTune")
            button.action = #selector(togglePopover)
            button.target = self
            statusContent.frame = button.bounds
            statusContent.autoresizingMask = [.width, .height]
            button.addSubview(statusContent)
        }

        MainActor.assumeIsolated {
            observeMenuBarTitle()
            PlayerStore.shared.bootstrap()
        }

        // Diagnostics: launched with TINYTUNE_DEBUG=1, the popover can be toggled
        // from outside (used to measure memory over many open/close cycles).
        if ProcessInfo.processInfo.environment["TINYTUNE_DEBUG"] == "1" {
            let center = DistributedNotificationCenter.default()
            center.addObserver(
                self, selector: #selector(togglePopover),
                name: Notification.Name("TinyTune.debug.togglePopover"), object: nil
            )
            center.addObserver(forName: Notification.Name("TinyTune.debug.next"), object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { PlayerStore.shared.next() }
            }
            center.addObserver(forName: Notification.Name("TinyTune.debug.search"), object: nil, queue: .main) { note in
                let text = note.object as? String ?? ""
                MainActor.assumeIsolated { PlayerStore.shared.searchText = text }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            PlayerStore.shared.librespot.stop()
        }
    }

    // MARK: - Popover

    @objc private func togglePopover() {
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button = statusItem.button else { return }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        MainActor.assumeIsolated {
            let store = PlayerStore.shared
            let host = NSHostingController(rootView: ContentView().environment(store))
            host.sizingOptions = .preferredContentSize
            popover.contentViewController = host
            store.popoverDidOpen()
        }
        self.popover = popover
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        // Drop the SwiftUI hierarchy and the popover window while closed.
        popover?.contentViewController = nil
        popover?.delegate = nil
        popover = nil
        MainActor.assumeIsolated {
            PlayerStore.shared.popoverDidClose()
        }
    }

    // MARK: - Menu bar title

    /// Updates the status item (fixed-width title, marquee when long) whenever
    /// `menuBarTitle` changes.
    @MainActor
    private func observeMenuBarTitle() {
        let store = PlayerStore.shared
        let title = withObservationTracking {
            store.menuBarTitle
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeMenuBarTitle() }
        }
        statusContent.title = title
        statusItem.length = statusContent.preferredWidth
    }

    // MARK: - Signals

    /// `kill`/`pkill` (SIGTERM) and Ctrl+C (SIGINT) should also stop librespot.
    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
    }
}
