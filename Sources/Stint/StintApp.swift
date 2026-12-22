import SwiftUI
import AppKit

@main
struct StintApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var model = TimerModel.shared
    @ObservedObject private var plan = PlanRunner.shared

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(model)
        } label: {
            // One short label: with a plan running the countdown replaces the elapsed time, so the
            // item never gets wider than before — a wide item is the first one macOS hides
            // behind the notch when the menu bar is full.
            MenuBarLabel(text: plan.isRunning ? plan.labelSuffix : model.labelText, firstRun: model.isFirstRun)
        }
        .menuBarExtraStyle(.window)

        Window("Review & log", id: "review") {
            ReviewView().environmentObject(model)
        }
        .defaultSize(width: 720, height: 560)
        .windowResizability(.contentSize)

        Window("Hours report", id: "report") {
            ReportView().environmentObject(model)
        }
        .defaultSize(width: 620, height: 560)

        Window("Stint Settings", id: "settings") {
            SettingsView().environmentObject(model)
        }
        .windowResizability(.contentSize)

        Window("Plan the day", id: "plan") {
            PlanView().environmentObject(model)
        }
        .defaultSize(width: 700, height: 520)

        // One window per segment id: opening the same segment twice just brings it forward.
        // Resizable from the content's minimum up: the timeline inside scrolls, so a long day
        // can be viewed in a short window instead of one that runs off the bottom of the screen.
        WindowGroup("Adjust times", id: "adjust", for: String.self) { $segmentId in
            if let id = segmentId { AdjustView(segmentId: id).environmentObject(model) }
        }
        .windowResizability(.contentMinSize)
    }
}

/// The menu bar text. It exists from launch, so it can also open the settings window the very
/// first time: a new menu bar icon alone is easy to miss.
private struct MenuBarLabel: View {
    let text: String
    let firstRun: Bool
    @Environment(\.openWindow) private var openWindow
    @State private var welcomed = false

    var body: some View {
        Text(text).monospacedDigit().onAppear {
            guard firstRun, !welcomed else { return }
            welcomed = true
            DispatchQueue.main.async {
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // One instance only. Opening the app again (Spotlight, a second copy in build/) would
        // otherwise start a twin with its own in-memory state, and the two overwrite each
        // other's segments.json.
        let me = ProcessInfo.processInfo.processIdentifier
        if NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "local.stint.timer")
            .contains(where: { $0.processIdentifier != me }) {
            let alert = NSAlert()
            alert.messageText = "Stint is already running"
            alert.informativeText = "It lives in the menu bar. If you can't see it, the menu bar is full and macOS has hidden it behind the notch: quit another menu bar app, or ⌘-drag icons to make room."
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.accessory)
        Task { @MainActor in Sync.shared.start(); Nudger.shared.start(); _ = PlanRunner.shared }
    }

    /// Opening the app while it is already running (Spotlight, Finder) doesn't start a second
    /// process — macOS sends this reopen to the live one. Without a Dock icon that looks like
    /// "nothing happens", so open the menu bar panel; if the item can't be found, say where it is.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let item = NSApp.windows
            .first { $0.className.contains("NSStatusBarWindow") }?
            .value(forKey: "statusItem") as? NSStatusItem
        let panelIsOpen = NSApp.windows.contains { $0.className.contains("MenuBarExtraWindow") && $0.isVisible }
        if let button = item?.button {
            if !panelIsOpen { button.performClick(nil) }  // a click toggles: don't close an open panel
        } else {
            let alert = NSAlert()
            alert.messageText = "Stint is running"
            alert.informativeText = "It lives in the menu bar, but its item isn't showing. Quit and reopen the app; if it is still missing, the menu bar is full — quit another menu bar app, or ⌘-drag icons to make room."
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
        return false
    }
}
