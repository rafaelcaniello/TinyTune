import AppKit
import SwiftUI

@main
struct TinyTuneApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = PlayerStore.shared

    var body: some Scene {
        MenuBarExtra {
            ContentView()
                .environment(store)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // No Dock icon even when run outside an .app bundle (swift run).
        NSApp.setActivationPolicy(.accessory)

        // `kill`/`pkill` (SIGTERM) and Ctrl+C (SIGINT) should also stop librespot.
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }

        MainActor.assumeIsolated {
            PlayerStore.shared.bootstrap()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            PlayerStore.shared.librespot.stop()
        }
    }
}

struct MenuBarLabel: View {
    let store: PlayerStore

    var body: some View {
        if let title = store.menuBarTitle {
            HStack(spacing: 4) {
                Image(systemName: "music.note")
                Text(title)
            }
        } else {
            Image(systemName: "music.note")
        }
    }
}
