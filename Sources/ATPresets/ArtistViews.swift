import AppKit
import SwiftUI

/// Artist field: type a name or pick one you already have (completes while typing). The name is only
/// applied when editing ends — otherwise "K", "KA", "KAY" would each briefly be an artist.
struct ArtistField: NSViewRepresentable {
    var value: String
    var artists: [String]
    var placeholder = "Artist"
    /// Changes when the field is about other presets: an edit in progress still goes to the old ones.
    var resetKey: AnyHashable
    /// Applies the name and returns how it is spelled ("luna" → "LUNA" when that exists).
    var onCommit: (String) -> String

    func makeNSView(context: Context) -> NSComboBox {
        let f = NSComboBox()
        f.completes = true
        f.numberOfVisibleItems = 12
        f.delegate = context.coordinator
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.show(self, in: f)
        return f
    }

    func updateNSView(_ f: NSComboBox, context: Context) {
        let c = context.coordinator
        if c.parent.resetKey != resetKey {
            let old = c.parent, typed = f.stringValue
            if f.currentEditor() != nil, typed != c.shown { DispatchQueue.main.async { _ = old.onCommit(typed) } }
            c.show(self, in: f)
        } else if f.currentEditor() == nil || f.stringValue == c.shown {
            c.show(self, in: f)
        } else {
            c.parent = self   // being typed in: leave the text alone
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSComboBoxDelegate {
        var parent: ArtistField
        /// The text as last set by us; only a change from it is applied.
        var shown = ""
        init(_ p: ArtistField) { parent = p }

        func show(_ p: ArtistField, in f: NSComboBox) {
            parent = p
            shown = p.value
            if f.stringValue != p.value { f.stringValue = p.value }
            if f.placeholderString != p.placeholder { f.placeholderString = p.placeholder }
            if (f.objectValues as? [String]) != p.artists { f.removeAllItems(); f.addItems(withObjectValues: p.artists) }
        }

        private func commit(_ f: NSComboBox) {
            guard f.stringValue != shown else { return }
            shown = parent.onCommit(f.stringValue)
            f.stringValue = shown
        }

        func controlTextDidEndEditing(_ n: Notification) { if let f = n.object as? NSComboBox { commit(f) } }

        func comboBoxWillDismiss(_ n: Notification) {
            guard let f = n.object as? NSComboBox else { return }
            let key = parent.resetKey
            DispatchQueue.main.async { [weak self] in   // the picked item is in the field only after this
                guard let self, self.parent.resetKey == key, f.indexOfSelectedItem >= 0 else { return }
                self.commit(f)
            }
        }
    }
}

/// "All Artists ▾" above the All Presets list: filter by artist; rename or export the one shown.
struct ArtistFilterMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let artists = model.artists
        Menu {
            ArtistFilterPicker(selection: Binding(get: { model.libraryArtist }, set: { model.filterLibrary($0) }))
            if let a = model.libraryArtist.artistName {
                Divider()
                Button("Rename “\(a)”…") { SetlistUI.renameArtist(model, a) }
                Button("Export Presets of “\(a)”…") {
                    SetlistUI.export(model, .presets(Set(model.library.filter(model.libraryArtist.includes).map(\.id))), name: a)
                }
            }
        } label: {
            Label(ArtistFilterPicker.label(model.libraryArtist), systemImage: "person.crop.circle").lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .disabled(artists.isEmpty)
        .help(artists.isEmpty ? "Give presets an artist first: select them and fill in Artist"
              : "Show the presets of one artist")
    }
}

/// The choices of an artist filter, with how many presets each has (as menu items).
struct ArtistFilterPicker: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: ArtistFilter

    static func label(_ f: ArtistFilter) -> String {
        switch f {
        case .all: return "All Artists"
        case .unassigned: return "No Artist"
        case .artist(let a): return a
        }
    }

    var body: some View {
        Picker("Artist", selection: $selection) {
            row(.all)
            ForEach(model.artists, id: \.self) { row(.artist($0)) }
            if model.library.contains(where: ArtistFilter.unassigned.includes) { row(.unassigned) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }

    private func row(_ f: ArtistFilter) -> some View {
        Text("\(Self.label(f))  (\(model.library.filter(f.includes).count))").tag(f)
    }
}

/// Shown instead of the editor when several presets are selected in All Presets.
struct MultiPresetView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let ids = model.libraryIDs
        let selected = model.library.filter { ids.contains($0.id) }
        let first = selected.first?.artist ?? ""
        let same = selected.allSatisfy { Preset.sameArtist($0.artist, first) }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("\(selected.count) presets selected").font(.title2.weight(.semibold))
                        HStack {
                            Text("Artist")
                            ArtistField(value: same ? first : "", artists: model.artists,
                                        placeholder: same ? "No artist" : "Several artists", resetKey: ids,
                                        onCommit: { model.setArtist($0, for: ids) })
                                .frame(maxWidth: 280)
                        }
                        Text("Type a name and press Return, or pick one. It is set for all \(selected.count) presets.")
                            .font(.caption).foregroundStyle(.secondary)
                        Divider()
                        HStack {
                            if let name = model.currentSetlist {
                                Button("Add to “\(name)”") { model.addToSetlist(model.librarySelection, after: model.selectedID) }
                                    .disabled(ids.allSatisfy(model.isInCurrentSetlist))
                            }
                            Button("Export…") { SetlistUI.export(model, .presets(ids), name: same && !first.isEmpty ? first : "Presets") }
                            Spacer()
                            Button("Delete…") { SetlistUI.deletePresets(model, ids) }
                        }
                    }
                    .padding(4)
                }
                Text(model.librarySelection.compactMap { model.preset($0)?.name }.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
