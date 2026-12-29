import AppKit
import SwiftUI

/// "Add Presets": search All Presets and add songs to the current setlist. Built for speed:
/// type part of a name (or a key like "Am"), press Return, type the next one… ↑ / ↓ choose a row.
/// No match → Return creates a new preset with that name. All state lives in `model.picker`.
struct PresetPickerView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let pk = model.picker {
            let matches = model.pickerMatches
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Add presets to “\(model.setlistTitle)”").font(.title3.weight(.semibold))
                    PickerSearchField(
                        text: Binding(get: { model.picker?.search ?? "" },
                                      set: { model.picker?.search = $0; model.picker?.highlighted = nil }),
                        onSubmit: { model.pickerSubmit() },
                        onMove: { model.pickerMoveHighlight($0) },
                        onCancel: {   // Esc: clears the search first, then closes
                            if model.picker?.search.isEmpty ?? true { model.picker = nil } else { model.picker?.search = "" }
                        })
                        .frame(height: 28)
                    HStack(alignment: .firstTextBaseline) {
                        Text(hint(pk))
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        if !model.artists.isEmpty {
                            Menu(ArtistFilterPicker.label(pk.artist)) {
                                ArtistFilterPicker(selection: Binding(get: { model.picker?.artist ?? .all },
                                                                      set: { model.picker?.artist = $0; model.picker?.highlighted = nil }))
                            }
                            .fixedSize()
                            .help("Show the presets of one artist. A new preset gets this artist.")
                        }
                    }
                }
                .padding(14)
                Divider()
                ScrollViewReader { proxy in
                    List {
                        ForEach(matches) { p in
                            PickerRow(preset: p, highlighted: p.id == pk.highlighted || (pk.highlighted == nil && p.id == firstAddable(matches)))
                                .id(p.id)
                        }
                        let typed = pk.search.trimmingCharacters(in: .whitespaces)
                        if !typed.isEmpty && !matches.contains(where: { $0.name.caseInsensitiveCompare(typed) == .orderedSame }) {
                            Button { model.pickerCreate() } label: {
                                Label("New preset “\(Preset.clampName(typed))”" + (pk.artist.artistName.map { " by \($0)" } ?? ""),
                                      systemImage: "plus.circle")
                                    .multilineTextAlignment(.leading)
                            }
                            .buttonStyle(.borderless)
                            .help(matches.isEmpty ? "Return creates it and adds it to the setlist" : "Creates it with default settings and adds it")
                        }
                        if model.pickerHiddenMatches > 0 {
                            Button("Show \(model.pickerHiddenMatches) more from other artists") {
                                model.picker?.artist = .all; model.picker?.highlighted = nil
                            }
                            .buttonStyle(.link)
                        }
                    }
                    .overlay {
                        if model.library.isEmpty && pk.search.trimmingCharacters(in: .whitespaces).isEmpty {
                            ContentUnavailableView("No presets yet", systemImage: "music.note.list",
                                                   description: Text("Type a song name and press Return to create it."))
                        }
                    }
                    .onChange(of: pk.highlighted) { _, id in if let id { proxy.scrollTo(id) } }
                }
                Divider()
                HStack {
                    let n = model.presets.count
                    Text((pk.added == 0 ? "" : "\(pk.added) added · ") + "\(n) song\(n == 1 ? "" : "s") in this setlist")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Done") { model.picker = nil }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(14)
            }
            .frame(minWidth: 460, idealWidth: 500, minHeight: 480, idealHeight: 600)
        }
    }

    private func firstAddable(_ matches: [Preset]) -> UUID? {
        matches.first { !model.isInCurrentSetlist($0.id) }?.id
    }

    private func hint(_ pk: PresetPicker) -> String {
        let place: String
        if let after = pk.insertAfter, let p = model.preset(after), model.isInCurrentSetlist(after) {
            place = "after “\(p.name.isEmpty ? "Untitled" : p.name)”"
        } else {
            place = "at the end"
        }
        return "Type a name or key, Return adds it \(place). ↑ ↓ choose · Esc closes."
    }
}

private struct PickerRow: View {
    @Environment(AppModel.self) private var model
    let preset: Preset
    let highlighted: Bool

    var body: some View {
        let inSet = model.isInCurrentSetlist(preset.id)
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(preset.name.isEmpty ? "Untitled" : preset.name).lineLimit(1)
                let others = model.setlists(containing: preset.id).filter { $0 != model.currentSetlist }
                let details = [preset.artist, others.isEmpty ? "" : "In " + others.map { "“\($0)”" }.joined(separator: ", ")]
                    .filter { !$0.isEmpty }
                if !details.isEmpty {
                    Text(details.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            Text(preset.keyName(model.config.params)).font(.callout).foregroundStyle(.secondary)
            if inSet {
                Label("Added", systemImage: "checkmark").labelStyle(.titleAndIcon).foregroundStyle(.secondary)
                    .frame(width: 80, alignment: .trailing)
            } else {
                Button("Add") { model.pickerAdd(preset.id) }
                    .frame(width: 80, alignment: .trailing)
            }
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 5).fill(highlighted && !inSet ? Color.accentColor.opacity(0.18) : .clear))
        .opacity(inSet ? 0.6 : 1)
    }
}

/// Search field that keeps the keyboard: Return → onSubmit, ↑ / ↓ → onMove. Focused when shown.
private struct PickerSearchField: NSViewRepresentable {
    @Binding var text: String
    var onSubmit: () -> Void
    var onMove: (Int) -> Void
    var onCancel: () -> Void

    func makeNSView(context: Context) -> NSSearchField {
        let f = NSSearchField(string: text)
        f.placeholderString = "Search by song name or key (e.g. Halo, Am)"
        f.sendsSearchStringImmediately = true
        f.delegate = context.coordinator
        DispatchQueue.main.async { f.window?.makeFirstResponder(f) }
        return f
    }

    func updateNSView(_ f: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != text { f.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: PickerSearchField
        init(_ p: PickerSearchField) { parent = p }

        func controlTextDidChange(_ n: Notification) {
            guard let f = n.object as? NSTextField else { return }
            let v = Preset.clampName(f.stringValue)
            if v != f.stringValue { f.stringValue = v }
            if v != parent.text { parent.text = v }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            switch sel {
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit(); return true
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1); return true
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1); return true
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel(); return true
            default: return false
            }
        }
    }
}
