import SwiftUI

@main
struct MeetMementoApp: App {
    @NSApplicationDelegateAdaptor(MeetMementoAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("MeetMemento", id: "main") {
            ContentView()
                .environmentObject(appDelegate.model)
                .environmentObject(appDelegate.model.settings)
                .environmentObject(appDelegate.model.library)
                .frame(minWidth: 780, minHeight: 520)
                .onAppear {
                    appDelegate.model.start()
                }
        }

        MenuBarExtra {
            MenuBarView()
                .environmentObject(appDelegate.model)
                .environmentObject(appDelegate.model.settings)
        } label: {
            Image(systemName: appDelegate.model.captureState == .recording ? "record.circle.fill" : "waveform.circle")
                .onAppear { appDelegate.model.start() }
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(appDelegate.model)
                .environmentObject(appDelegate.model.settings)
        }
    }
}

@MainActor
final class MeetMementoAppDelegate: NSObject, NSApplicationDelegate {
    private var windowObservers: [NSObjectProtocol] = []
    let model = AppModel()
    private var recreatedMainWindow: NSWindow?
    private var isFinishingActiveRecording = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        observeWindowVisibility()
        // Keep a normal Dock identity even when the library window is closed.
        // The recorder still runs in the background, while clicking the app can
        // always bring the library back without relying on accessory-app events.
        NSApp.setActivationPolicy(.regular)
        let backgroundLaunch = CommandLine.arguments.contains("--background")
        if UserDefaults.standard.bool(forKey: "recordingConsentAcknowledgedV1"), backgroundLaunch {
            // A background login launch stays out of the way. The Dock icon
            // remains available and a later click recreates the main window.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                guard !NSApp.isActive else { return }
                NSApp.windows.filter(\.canBecomeMain).forEach { $0.orderOut(nil) }
            }
        } else {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.showMainWindow()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) else { return }
        showMainWindow(activate: false)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppDiagnostics.shared.record("App terminated")
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.activeCapture != nil else { return .terminateNow }
        guard !isFinishingActiveRecording else { return .terminateLater }
        isFinishingActiveRecording = true
        Task { @MainActor in
            await model.stopRecording()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func observeWindowVisibility() {
        let center = NotificationCenter.default
        windowObservers.append(center.addObserver(
            forName: NSWindow.didBecomeMainNotification,
            object: nil,
            queue: .main
        ) { _ in
            NSApp.setActivationPolicy(.regular)
        })
        windowObservers.append(center.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { _ in
            NSApp.setActivationPolicy(.regular)
        })
    }

    private func showMainWindow(activate: Bool = true) {
        NSApp.setActivationPolicy(.regular)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else if let window = recreatedMainWindow {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            let rootView = ContentView()
                .environmentObject(model)
                .environmentObject(model.settings)
                .environmentObject(model.library)
                .frame(minWidth: 780, minHeight: 520)
            let controller = NSHostingController(rootView: rootView)
            let window = NSWindow(contentViewController: controller)
            window.title = "MeetMemento"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.minSize = NSSize(width: 780, height: 520)
            window.setContentSize(NSSize(width: 1180, height: 760))
            window.center()
            window.isReleasedWhenClosed = false
            recreatedMainWindow = window
            window.makeKeyAndOrderFront(nil)
        }
        if activate { NSApp.activate(ignoringOtherApps: true) }
    }
}
