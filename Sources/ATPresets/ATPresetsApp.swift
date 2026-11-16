import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare binary (swift run) rather than from the .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
struct ATPresetsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let model: AppModel   // App is created once, so a plain stored model is fine

    init() {
        if CommandLine.arguments.contains("--selftest") { SelfTest.run() }
        model = AppModel()
    }

    var body: some Scene {
        Window("ATPresets", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1040, minHeight: 620)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Blank Setlist") { SetlistUI.newSetlist(model) }.keyboardShortcut("n", modifiers: .command)
                Menu("Open Setlist") {
                    ForEach(model.savedSetlists, id: \.self) { name in
                        Button(name) { SetlistUI.open(model, name) }
                    }
                }
                Divider()
                Button("Import Songs from File…") { SetlistUI.importFromFile(model) }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save Setlist") { SetlistUI.save(model) }.keyboardShortcut("s", modifiers: .command)
                Button("Save Setlist As…") { SetlistUI.saveAs(model) }.keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
                Button("Clear Setlist…") { SetlistUI.clear(model) }
                Button("Show Setlists Folder") { model.revealSetlistsFolder() }
            }
            CommandGroup(after: .toolbar) {
                Button(model.showMonitor ? "Hide MIDI Monitor" : "Show MIDI Monitor") { model.showMonitor.toggle() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
            }
            CommandMenu("Preset") {
                Button("Previous Preset") { model.previous() }.keyboardShortcut("[", modifiers: .command)
                Button("Next Preset") { model.next() }.keyboardShortcut("]", modifiers: .command)
                Button(model.isLive ? "Send Current Preset" : "Test Send Current Preset") { model.sendCurrent() }
                    .keyboardShortcut("r", modifiers: .command)
                Divider()
                Button("Preset Mode (editing)") { model.setMode(.preset) }.keyboardShortcut("1", modifiers: .command)
                Button("Show Mode (live)") { model.setMode(.show) }.keyboardShortcut("2", modifiers: .command)
                Divider()
                Button("Toggle Auto-Tune Bypass") { model.toggleBypass() }.keyboardShortcut("b", modifiers: .command)
                Button(model.autoTuneWindowOpen ? "Hide Auto-Tune Window" : "Show Auto-Tune Window") { model.toggleAutoTuneWindow() }.keyboardShortcut("u", modifiers: .command)
                Divider()
                Button("New Preset") { model.addPreset() }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Duplicate Preset") { model.duplicatePreset() }.keyboardShortcut("d", modifiers: .command)
            }
        }
    }
}
