import AppKit
import SwiftUI

/// Setlist flows with the confirmations around them (plain NSAlerts — simple and modal).
@MainActor
enum SetlistUI {
    // MARK: Actions

    static func newSetlist(_ model: AppModel) {
        guard confirmLeavingChanges(model, action: "starting a new setlist") else { return }
        model.newSetlist()
    }

    static func open(_ model: AppModel, _ name: String) {
        if name == model.currentSetlist && !model.setlistDirty { return }
        if name == model.currentSetlist {
            // Re-opening the current setlist = revert to saved.
            guard confirm("Revert “\(name)” to the saved version?",
                          "Your unsaved changes to this setlist will be lost.", ok: "Revert", destructive: true) else { return }
        } else {
            guard confirmLeavingChanges(model, action: "opening “\(name)”") else { return }
        }
        model.openSetlist(name)
    }

    @discardableResult
    static func save(_ model: AppModel) -> Bool {
        if let name = model.currentSetlist { return model.saveSetlist(as: name) }
        return saveAs(model)
    }

    @discardableResult
    static func saveAs(_ model: AppModel) -> Bool {
        let suggested = model.currentSetlist.map { "\($0) copy" } ?? model.suggestedSetlistName ?? ""
        guard let name = askName(title: "Save setlist as", message: "e.g. the artist or show name (max \(SetlistFile.maxNameLength) characters).",
                                 defaultValue: suggested) else { return false }
        if name != model.currentSetlist && model.setlistExists(name) {
            guard confirm("A setlist named “\(name)” already exists.", "Replace it with the current presets?",
                          ok: "Replace", destructive: true) else { return false }
        }
        return model.saveSetlist(as: name)
    }

    static func clear(_ model: AppModel) {
        guard !model.presets.isEmpty else { return }
        let extra = model.currentSetlist == nil ? "" : " The saved file is only changed when you save."
        guard confirm("Clear all \(model.presets.count) presets from “\(model.setlistTitle)”?",
                      "This removes every preset from the list.\(extra)", ok: "Clear All", destructive: true) else { return }
        model.clearSetlist()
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
        guard let imp = model.importReview else { return }
        if imp.replace {
            guard confirmLeavingChanges(model, action: "starting a new setlist from “\(imp.fileName)”") else { return }
        }
        model.applyImport()
    }

    static func delete(_ model: AppModel, _ name: String) {
        guard confirm("Delete the saved setlist “\(name)”?", "The file is removed permanently. Presets currently in the list stay until you change setlist.",
                      ok: "Delete", destructive: true) else { return }
        model.deleteSavedSetlist(name)
    }

    // MARK: Dialog helpers

    /// true = OK to replace the working list (saved, discarded, or nothing to lose).
    private static func confirmLeavingChanges(_ model: AppModel, action: String) -> Bool {
        guard model.setlistDirty else { return true }
        let a = NSAlert()
        a.messageText = "Save changes to “\(model.setlistTitle)” before \(action)?"
        a.informativeText = "If you don't save, your changes to this setlist will be lost."
        a.addButton(withTitle: "Save")
        let dont = a.addButton(withTitle: "Don't Save")
        dont.hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn: return save(model)
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    private static func confirm(_ title: String, _ info: String, ok: String, destructive: Bool) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        let b = a.addButton(withTitle: ok)
        b.hasDestructiveAction = destructive
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    private static func askName(title: String, message: String, defaultValue: String) -> String? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        let field = NSTextField(string: defaultValue)
        field.placeholderString = "Setlist name"
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        a.accessoryView = field
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        while a.runModal() == .alertFirstButtonReturn {
            if let name = SetlistFile.sanitizeName(field.stringValue) { return name }
            NSSound.beep()   // empty name — keep the dialog open
        }
        return nil
    }
}

/// "Setlist ▾" menu shown above the preset list.
struct SetlistBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Menu {
                SetlistMenuItems()
            } label: {
                Label(model.setlistTitle + (model.setlistDirty ? " •" : ""), systemImage: "music.note.list")
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .help(model.setlistDirty ? "Setlist has unsaved changes" : "Setlist")
            Spacer(minLength: 0)
            if model.setlistDirty {
                Button("Save") { SetlistUI.save(model) }
                    .controlSize(.small)
                    .help("Save setlist (⌘S)")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
    }
}

/// Shared by the setlist menu and the File menu.
struct SetlistMenuItems: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("New Blank Setlist") { SetlistUI.newSetlist(model) }
        Menu("Open Setlist") {
            if model.savedSetlists.isEmpty {
                Text("No saved setlists yet")
            }
            ForEach(model.savedSetlists, id: \.self) { name in
                Button((name == model.currentSetlist ? "✓ " : "    ") + name) { SetlistUI.open(model, name) }
            }
        }
        Divider()
        Button("Save Setlist") { SetlistUI.save(model) }
        Button("Save Setlist As…") { SetlistUI.saveAs(model) }
        Divider()
        Button("Clear Setlist…") { SetlistUI.clear(model) }.disabled(model.presets.isEmpty)
        if let name = model.currentSetlist {
            Button("Delete Saved Setlist “\(name)”…") { SetlistUI.delete(model, name) }
        }
        Divider()
        Button("Show Setlists Folder") { model.revealSetlistsFolder() }
    }
}
