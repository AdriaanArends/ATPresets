import AppKit
import SwiftUI

/// Setlist flows with the confirmations around them (plain NSAlerts — simple and modal).
@MainActor
enum SetlistUI {
    // MARK: Actions

    /// "New Setlist…": asks for a name, creates it empty, then opens "Add Presets" to fill it.
    static func newSetlist(_ model: AppModel) {
        guard let name = askName(title: "New setlist", message: "e.g. the artist or show name (max \(SetlistFile.maxNameLength) characters). Then pick its songs from All Presets.",
                                 defaultValue: SetlistFile.uniqueName("New Setlist", taken: model.takenSetlistNames), ok: "Create",
                                 taken: model.takenSetlistNames) else { return }
        model.createSetlist(name)
        model.openPicker()
    }

    static func open(_ model: AppModel, _ name: String) {
        guard name != model.currentSetlist else { return }
        model.openSetlist(name)
    }

    static func rename(_ model: AppModel) {
        guard let old = model.currentSetlist,
              let name = askName(title: "Rename setlist", message: "New name for “\(old)”.", defaultValue: old, ok: "Rename",
                                 taken: model.takenSetlistNames.filter { $0 != old }) else { return }
        model.renameSetlist(old, to: name)
    }

    static func duplicate(_ model: AppModel) {
        guard let source = model.currentSetlist,
              let name = askName(title: "Duplicate setlist", message: "Name for the copy of “\(source)”. It uses the same presets.",
                                 defaultValue: SetlistFile.uniqueName("\(source) copy", taken: model.takenSetlistNames), ok: "Duplicate",
                                 taken: model.takenSetlistNames) else { return }
        model.duplicateSetlist(source, as: name)
    }

    static func clear(_ model: AppModel) {
        guard !model.presets.isEmpty else { return }
        guard confirm("Remove all \(model.presets.count) songs from “\(model.setlistTitle)”?",
                      "The presets stay in All Presets.", ok: "Remove All", destructive: true) else { return }
        model.clearSetlist()
    }

    static func delete(_ model: AppModel, _ name: String) {
        guard confirm("Delete the setlist “\(name)”?", "Its presets stay in All Presets.",
                      ok: "Delete", destructive: true) else { return }
        model.deleteSetlist(name)
    }

    /// Deletes a preset from All Presets, after saying which setlists lose it.
    static func deletePreset(_ model: AppModel, _ id: UUID?) {
        guard let id, let p = model.preset(id) else { return }
        let used = model.setlists(containing: id)
        let name = p.name.isEmpty ? "Untitled" : p.name
        let info = used.isEmpty ? "It isn't in any setlist."
            : "It is also removed from \(used.count == 1 ? "the setlist" : "\(used.count) setlists:") \(used.map { "“\($0)”" }.joined(separator: ", "))."
        guard confirm("Delete the preset “\(name)”?", info, ok: "Delete", destructive: true) else { return }
        model.deletePreset(id)
    }

    /// File › Import Songs from File…
    static func importFromFile(_ model: AppModel) {
        let panel = NSOpenPanel()
        panel.title = "Import Songs"
        panel.message = "Choose a song list (text, Word, PDF or a photo) with song names and keys."
        panel.prompt = "Read Songs"
        panel.allowedContentTypes = SongListReader.supportedTypes
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.beginImport(url) }
    }

    /// The review sheet's Import button.
    static func confirmImport(_ model: AppModel) {
        model.applyImport()
    }

    // MARK: Dialog helpers

    private static func confirm(_ title: String, _ info: String, ok: String, destructive: Bool) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        let b = a.addButton(withTitle: ok)
        b.hasDestructiveAction = destructive
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Asks for a setlist name. Keeps the dialog open (with a hint) while the name is empty or taken.
    private static func askName(title: String, message: String, defaultValue: String, ok: String, taken: [String]) -> String? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        let field = NSTextField(string: defaultValue)
        field.placeholderString = "Setlist name"
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        a.accessoryView = field
        a.addButton(withTitle: ok)
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        while a.runModal() == .alertFirstButtonReturn {
            guard let name = SetlistFile.sanitizeName(field.stringValue) else { NSSound.beep(); continue }
            if taken.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                a.informativeText = "There is already a setlist called “\(name)”. Choose another name."
                NSSound.beep(); continue
            }
            return name
        }
        return nil
    }
}

/// Shared by the setlist menu above the list and the File menu.
struct SetlistMenuItems: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("New Setlist…") { SetlistUI.newSetlist(model) }
        Menu("Open Setlist") {
            if model.savedSetlists.isEmpty {
                Text("No setlists yet")
            }
            ForEach(model.savedSetlists, id: \.self) { name in
                Button((name == model.currentSetlist ? "✓ " : "    ") + name + "  (\(model.setlistOrder[name]?.count ?? 0))") {
                    SetlistUI.open(model, name)
                }
            }
        }
        Divider()
        Button("Add Presets to Setlist…") { model.openPicker() }.disabled(model.currentSetlist == nil)
        Button("Rename Setlist…") { SetlistUI.rename(model) }.disabled(model.currentSetlist == nil)
        Button("Duplicate Setlist…") { SetlistUI.duplicate(model) }.disabled(model.currentSetlist == nil)
        Button("Remove All Songs…") { SetlistUI.clear(model) }.disabled(model.presets.isEmpty)
        if let name = model.currentSetlist {
            Button("Delete Setlist “\(name)”…") { SetlistUI.delete(model, name) }
        }
        Divider()
        Button("Show Setlists Folder") { model.revealSetlistsFolder() }
    }
}

/// "♫ Setlist name ▾" above the setlist: switch, create, rename… (the songs are listed below it).
struct SetlistBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Menu {
                SetlistMenuItems()
            } label: {
                Label(model.setlistTitle, systemImage: "music.note.list").lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .help("Setlist — switch, create, rename or delete setlists")
            Spacer(minLength: 0)
            if model.currentSetlist != nil {
                Text("\(model.presets.count) song\(model.presets.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary).fixedSize()
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
    }
}
