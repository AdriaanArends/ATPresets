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
                .frame(minWidth: 1090, minHeight: 620)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Setlist…") { SetlistUI.newSetlist(model) }.keyboardShortcut("n", modifiers: .command)
                Menu("Open Setlist") {
                    ForEach(model.savedSetlists, id: \.self) { name in
                        Button((name == model.currentSetlist ? "✓ " : "") + name) { SetlistUI.open(model, name) }
                    }
                }
                Button("Add Presets to Setlist…") { model.openPicker() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(model.currentSetlist == nil)
                Divider()
                Button("Import…") { SetlistUI.importFromFile(model) }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                Button("Export Setlist…") { SetlistUI.exportSetlist(model) }.disabled(model.currentSetlist == nil)
                Button("Export All Presets and Setlists…") { SetlistUI.exportEverything(model) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(model.library.isEmpty)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Rename Setlist…") { SetlistUI.rename(model) }.disabled(model.currentSetlist == nil)
                Button("Duplicate Setlist…") { SetlistUI.duplicate(model) }.disabled(model.currentSetlist == nil)
                Button("Remove All Songs…") { SetlistUI.clear(model) }.disabled(model.presets.isEmpty)
                Divider()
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
                // Not in SHOW mode: a new preset would go into the show and be recalled live.
                Button("New Preset") { model.addPreset() }.keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(model.isLive)
                Button("Duplicate Preset") { model.duplicatePreset() }.keyboardShortcut("d", modifiers: .command)
                    .disabled(model.isLive)
                Divider()
                Button("Setlist") { model.sidebarTab = .setlist }.keyboardShortcut("l", modifiers: .command)
                    .disabled(model.isLive)
                Button("All Presets") { model.sidebarTab = .library }.keyboardShortcut("l", modifiers: [.command, .shift])
                    .disabled(model.isLive)
            }
        }
    }
}
