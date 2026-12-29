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
    static func deletePresets(_ model: AppModel, _ ids: Set<UUID>) {
        let presets = model.library.filter { ids.contains($0.id) }
        guard let p = presets.first else { return }
        let one = presets.count == 1
        let used = model.savedSetlists.filter { name in model.setlistOrder[name]?.contains(where: ids.contains) == true }
        let info = used.isEmpty ? (one ? "It isn't in any setlist." : "None of them is in a setlist.")
            : "\(one ? "It is" : "They are") also removed from \(used.count == 1 ? "the setlist" : "\(used.count) setlists:") \(used.map { "“\($0)”" }.joined(separator: ", "))."
        guard confirm(one ? "Delete the preset “\(p.name.isEmpty ? "Untitled" : p.name)”?" : "Delete \(presets.count) presets?",
                      info, ok: "Delete", destructive: true) else { return }
        model.deletePresets(ids)
    }

    /// Asks for an artist's new name. An existing name joins the two.
    static func renameArtist(_ model: AppModel, _ old: String) {
        guard let new = askText(title: "Rename artist", message: "New name for “\(old)”, in all its presets. The name of an artist you already have joins the two.",
                                defaultValue: old, ok: "Rename") else { return }
        model.renameArtist(old, to: new)
    }

    /// Right-click › Set Artist › New Artist…
    static func newArtist(_ model: AppModel, for ids: Set<UUID>) {
        guard let name = askText(title: "New artist", message: "Set for \(ids.count == 1 ? "this preset" : "\(ids.count) presets").",
                                 defaultValue: "", ok: "Set Artist") else { return }
        model.setArtist(name, for: ids)
    }

    // MARK: Export

    static func exportSetlist(_ model: AppModel) {
        guard let name = model.currentSetlist else { return }
        export(model, .setlist(name), name: name)
    }

    static func exportEverything(_ model: AppModel) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        export(model, .everything, name: "ATPresets \(f.string(from: Date()))")
    }

    /// Asks where to save, and exports there.
    static func export(_ model: AppModel, _ scope: AppModel.ExportScope, name: String) {
        let panel = NSSavePanel()
        panel.title = "Export"
        panel.prompt = "Export"
        panel.message = "The file can be imported in ATPresets on any Mac (File › Import…)."
        panel.allowedContentTypes = [PresetExportFile.contentType]
        panel.nameFieldStringValue = (SetlistFile.sanitizeName(name) ?? "Presets") + "." + PresetExportFile.fileExtension
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.export(scope, to: url)
        } catch {
            let a = NSAlert(error: error)
            a.messageText = "The export could not be saved"
            a.informativeText = error.localizedDescription
            a.runModal()
        }
    }

    /// File › Import…
    static func importFromFile(_ model: AppModel) {
        let panel = NSOpenPanel()
        panel.title = "Import"
        panel.message = "Choose a song list (text, Word, PDF or a photo) with song names and keys, or a file exported from ATPresets."
        panel.prompt = "Import"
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

    /// Asks for a text (nil = cancelled or empty).
    private static func askText(title: String, message: String, defaultValue: String, ok: String) -> String? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        let field = NSTextField(string: defaultValue)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        a.accessoryView = field
        a.addButton(withTitle: ok)
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let s = Preset.cleanArtist(field.stringValue)
        return s.isEmpty ? nil : s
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
        Button("Export Setlist…") { SetlistUI.exportSetlist(model) }.disabled(model.currentSetlist == nil)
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
