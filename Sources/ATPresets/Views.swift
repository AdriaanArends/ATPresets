import AppKit
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            ModeBar()
            Divider()
            // Every pane must be height-flexible; otherwise, when the list/editor is empty the split
            // view shrinks to its content and the whole layout floats in the middle of the window.
            mainSplit
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .navigationTitle("ATPresets \(AppInfo.label) — \(model.setlistTitle)")
        // Song-list import: drop a file anywhere on the window (or File › Import Songs from File…).
        .onDrop(of: [.fileURL], isTargeted: Binding(get: { model.importDropTargeted },
                                                    set: { model.importDropTargeted = $0 })) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in await model.beginImport(url) }
            }
            return true
        }
        .overlay {
            if model.importDropTargeted || model.importBusy {
                ZStack {
                    Color.accentColor.opacity(0.08)
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                        .padding(8)
                    VStack(spacing: 10) {
                        if model.importBusy { ProgressView() }
                        Text(model.importBusy ? "Reading songs…" : "Drop to import a song list or an ATPresets export")
                            .font(.title2.weight(.semibold))
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .allowsHitTesting(false)
            }
        }
        .sheet(item: Binding(get: { model.importReview }, set: { model.importReview = $0 })) { _ in
            SongImportView().environment(model)
        }
        .sheet(item: Binding(get: { model.picker }, set: { model.picker = $0 })) { _ in
            PresetPickerView().environment(model)
        }
        .alert("Some of your files could not be loaded", isPresented: Binding(get: { model.startupWarning != nil },
                                                                   set: { if !$0 { model.startupWarning = nil } })) {
            Button("Show Data Folder") { model.startupWarning = nil; model.revealDataFolder() }
            Button("OK") { model.startupWarning = nil }
        } message: {
            Text(model.startupWarning ?? "")
        }
        .alert("Already in ATPresets", isPresented: Binding(get: { model.pendingImport != nil },
                                                            set: { if !$0 { model.pendingImport = nil } }),
               presenting: model.pendingImport) { pending in
            Button("Keep Both") { model.finishImport(pending, .keepBoth) }
            Button("Replace Mine", role: .destructive) { model.finishImport(pending, .replace) }
            Button("Cancel", role: .cancel) { model.pendingImport = nil }
        } message: { Text($0.message) }
        .alert("Import finished", isPresented: Binding(get: { model.importSummary != nil },
                                                       set: { if !$0 { model.importSummary = nil } })) {
            Button("OK") { model.importSummary = nil }
        } message: {
            Text(model.importSummary ?? "")
        }
        .alert("Import failed", isPresented: Binding(get: { model.importError != nil },
                                                     set: { if !$0 { model.importError = nil } })) {
            Button("OK") { model.importError = nil }
        } message: {
            Text(model.importError ?? "")
        }
    }

    @ViewBuilder
    private var mainSplit: some View {
        if model.isLive {
            // SHOW mode: setlist + the stage view, with a collapsible MIDI Monitor underneath.
            HSplitView {
                PresetListView()
                    .frame(minWidth: 210, idealWidth: 270, maxWidth: 380, maxHeight: .infinity)
                ZStack {
                    if model.showMonitor {
                        VSplitView {
                            // Tall enough for a warning, the song, the tiles and the first lines of the notes.
                            ShowView().frame(minHeight: 480, maxHeight: .infinity)
                            // Capped so the stage info always keeps most of the height.
                            MonitorView().frame(minHeight: 100, idealHeight: 180, maxHeight: 260)
                        }
                    } else {
                        VStack(spacing: 0) {
                            ShowView()
                            Divider()
                            MonitorCollapsedBar()
                        }
                    }
                }
                // As wide as the editor and setup panes together, so the song list keeps its width in both modes.
                .frame(minWidth: 861, maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            editSplit
        }
    }

    private var editSplit: some View {
        HSplitView {
            PresetListView()
                .frame(minWidth: 210, idealWidth: 270, maxWidth: 380, maxHeight: .infinity)
            // In a container: when the editor swaps its content (nothing / one / several presets selected)
            // the split view would otherwise see a new pane and shrink the sidebar.
            ZStack { PresetEditorView() }
                .frame(minWidth: 450, idealWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
            ZStack {   // a container, for the same reason: showing or hiding the monitor keeps the width
                if model.showMonitor {
                    VSplitView {
                        SetupView().frame(minHeight: 220, idealHeight: 380)
                        MonitorView().frame(minHeight: 160)
                    }
                } else {
                    VStack(spacing: 0) {
                        SetupView()
                        Divider()
                        MonitorCollapsedBar()
                    }
                }
            }
            .frame(minWidth: 410, idealWidth: 460, maxHeight: .infinity)
        }
    }
}

// MARK: - Mode bar

struct ModeBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            Picker("", selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                Text("PRESET").tag(AppMode.preset)
                Text("SHOW").tag(AppMode.show)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 200)
            .help("⌘1 Preset mode · ⌘2 Show mode")
            if model.isLive {
                Label(model.outputProblem == nil ? "LIVE — changes and preset switches are sent" : "LIVE — but no MIDI output",
                      systemImage: "dot.radiowaves.left.and.right")
                    .foregroundStyle(.red)
            } else {
                Text("Editing")
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(model.isLive ? Color.red.opacity(0.10) : Color.clear)
    }
}

// MARK: - Preset list (sidebar)

/// PRESET mode: "Setlist" (the songs of the current show, in order) and "All Presets" (every preset).
/// SHOW mode: only the setlist.
struct PresetListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if !model.isLive {
                Picker("", selection: Binding(get: { model.sidebarTab }, set: { model.sidebarTab = $0 })) {
                    Text("Setlist").tag(SidebarTab.setlist)
                    Text("All Presets").tag(SidebarTab.library)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 2)
                .help("Setlist: the songs of the current show, in order · All Presets: every preset you have")
            }
            if model.isLive || model.sidebarTab == .setlist {
                SetlistPane()
            } else {
                LibraryPane()
            }
        }
    }
}

private struct SetlistPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            SetlistBar()
            Divider()
            if model.currentSetlist == nil {
                ContentUnavailableView {
                    Label("No setlist", systemImage: "music.note.list")
                } actions: {
                    Button("New Setlist…") { SetlistUI.newSetlist(model) }
                    if !model.savedSetlists.isEmpty {
                        Menu("Open Setlist") {
                            ForEach(model.savedSetlists, id: \.self) { name in Button(name) { SetlistUI.open(model, name) } }
                        }
                        .fixedSize()
                    }
                }
                .frame(maxHeight: .infinity)
            } else if model.presets.isEmpty {
                ContentUnavailableView {
                    Label("No songs yet", systemImage: "music.note.list")
                } description: {
                    Text("Pick presets for this show from All Presets.")
                } actions: {
                    Button("Add Presets…") { model.openPicker() }
                }
                .frame(maxHeight: .infinity)
            } else {
                // Clicking empty space in the list reports a nil selection; ignore it so a song stays selected.
                List(selection: Binding(get: { model.selectedID }, set: { if let id = $0 { model.select(id) } })) {
                    ForEach(Array(model.presets.enumerated()), id: \.element.id) { i, p in
                        let notSent = p.id == model.selectedID && model.currentSongNotSent
                        HStack(spacing: 6) {
                            Text("\(i + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
                            Text(p.name.isEmpty ? "Untitled" : p.name).lineLimit(1).layoutPriority(1)   // the artist shrinks first
                            Spacer(minLength: 4)
                            if model.setlistIsMixed, !p.artist.isEmpty {
                                ViewThatFits(in: .horizontal) {   // whole, shortened, or left out: never a single letter
                                    Text(p.artist).lineLimit(1)
                                    Text(p.artist).lineLimit(1).frame(width: 64, alignment: .trailing)
                                    Color.clear.frame(width: 0, height: 0)
                                }
                                .font(.caption).foregroundStyle(.secondary)
                            }
                            if notSent {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                    .help("Not sent to Auto-Tune yet — click to send")
                            }
                            if !p.notes.isEmpty { Image(systemName: "note.text").foregroundStyle(.secondary) }
                            Text(p.shortKeyName(model.config.params)).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                        }
                        .contentShape(Rectangle())
                        // The list ignores a click on the song that's already selected, so an unsent one
                        // needs its own click to send it.
                        .simultaneousGesture(TapGesture().onEnded { model.sendCurrent() }, including: notSent ? .all : .subviews)
                        .tag(p.id)
                        .contextMenu {
                            // On stage the current song can't be removed (the next one would be recalled live).
                            Button("Remove from Setlist") { model.removeFromSetlist(p.id) }
                                .disabled(model.isLive && p.id == model.selectedID)
                            if !model.isLive {
                                Button("Show in All Presets") { model.sidebarTab = .library; model.selectInLibrary(p.id) }
                            }
                        }
                    }
                    .onMove { model.movePresets(from: $0, to: $1) }
                }
            }
            Divider()
            HStack(spacing: 4) {
                Button { model.openPicker() } label: { Label("Add", systemImage: "plus") }
                    .help("Add presets to this setlist (⇧⌘A)")
                    .disabled(model.currentSetlist == nil)
                if !model.isLive {   // on stage, removing the current song would recall the next one
                    Button { model.removeFromSetlist(model.selectedID) } label: { Image(systemName: "minus") }
                        .help("Remove the selected song from this setlist (the preset stays in All Presets)")
                        .disabled(model.selectedID == nil)
                }
                Spacer()
                Button { model.previous() } label: { Image(systemName: "chevron.up") }.help("Previous song (⌘[)")
                Button { model.next() } label: { Image(systemName: "chevron.down") }.help("Next song (⌘])")
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
    }
}

private struct LibraryPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let sections = model.librarySections
        // Headings only once artists are in use, and not when the filter already says whose they are.
        let headings = model.libraryArtist == .all && !model.artists.isEmpty
        VStack(spacing: 0) {
            TextField("Search presets", text: Binding(get: { model.librarySearch }, set: { model.librarySearch = $0 }))
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 8).padding(.top, 6)
            HStack {
                ArtistFilterMenu()
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            Divider()
            if sections.isEmpty {
                ContentUnavailableView(model.library.isEmpty ? "No presets" : "No match",
                                       systemImage: "magnifyingglass",
                                       description: Text(model.library.isEmpty ? "Create one with +." : "No preset name, artist or key matches “\(model.librarySearch)”\(model.libraryArtist == .all ? "" : " in \(ArtistFilterPicker.label(model.libraryArtist))")."))
                    .frame(maxHeight: .infinity)
            } else {
                List(selection: Binding(get: { model.libraryIDs }, set: { model.selectInLibrary($0) })) {
                    ForEach(sections, id: \.artist) { section in
                        if headings {
                            Section(section.artist.isEmpty ? "No Artist" : section.artist) {
                                ForEach(section.presets) { LibraryRow(preset: $0) }
                            }
                        } else {
                            ForEach(section.presets) { LibraryRow(preset: $0) }
                        }
                    }
                }
                .id(headings)   // rebuilt when headings come or go: changing them in place upsets the table
            }
            Divider()
            HStack(spacing: 4) {
                Button { model.addPreset() } label: { Image(systemName: "plus") }.help("New preset (⇧⌘N)")
                Button { model.duplicatePreset() } label: { Image(systemName: "plus.square.on.square") }.help("Duplicate preset (⌘D)")
                    .disabled(model.libraryID == nil)
                Button { SetlistUI.deletePresets(model, model.libraryIDs) } label: { Image(systemName: "minus") }
                    .help("Delete the selected presets (also from every setlist they're in)")
                    .disabled(model.libraryIDs.isEmpty)
                Spacer()
                Text("\(model.library.count)").font(.caption).foregroundStyle(.secondary).help("\(model.library.count) presets")
                AddToSetlistButton()
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
    }
}

private struct LibraryRow: View {
    @Environment(AppModel.self) private var model
    let preset: Preset

    var body: some View {
        let inSet = model.isInCurrentSetlist(preset.id)
        HStack(spacing: 6) {
            Text(preset.name.isEmpty ? "Untitled" : preset.name).lineLimit(1)
            Spacer(minLength: 4)
            if inSet {
                Image(systemName: "music.note.list").foregroundStyle(Color.accentColor)
                    .help("In “\(model.setlistTitle)”")
            }
            Text(preset.shortKeyName(model.config.params)).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
        .tag(preset.id)
        .contextMenu {
            // Right-clicking one of several selected presets is about all of them.
            let ids = model.libraryIDs.contains(preset.id) ? model.libraryIDs : [preset.id]
            if let name = model.currentSetlist {
                if ids.count == 1 && inSet {
                    Button("Remove from “\(name)”") { model.removeFromSetlist(preset.id) }
                } else {
                    Button("Add to “\(name)”") {
                        model.addToSetlist(ids.count == 1 ? [preset.id] : model.librarySelection, after: model.selectedID)
                    }
                }
            }
            if ids.count == 1 {
                Button("Duplicate") { model.selectInLibrary(preset.id); model.duplicatePreset() }
            }
            Menu("Set Artist") {
                ForEach(model.artists, id: \.self) { a in Button(a) { model.setArtist(a, for: ids) } }
                Divider()
                Button("New Artist…") { SetlistUI.newArtist(model, for: ids) }
                Button("No Artist") { model.setArtist("", for: ids) }
            }
            Button("Export…") { SetlistUI.export(model, .presets(ids), name: ids.count == 1 ? preset.name : "Presets") }
            Divider()
            Button(ids.count == 1 ? "Delete…" : "Delete \(ids.count) Presets…") { SetlistUI.deletePresets(model, ids) }
        }
    }
}

/// All Presets footer: puts the selected preset into the current setlist, after the current song.
private struct AddToSetlistButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.libraryIDs.isEmpty, model.currentSetlist != nil {
            if model.libraryIDs.allSatisfy(model.isInCurrentSetlist) {
                Label("In Setlist", systemImage: "checkmark").foregroundStyle(.secondary).labelStyle(.titleAndIcon)
                    .help("In “\(model.setlistTitle)”")
            } else {
                Button { model.addToSetlist(model.librarySelection, after: model.selectedID) } label: {
                    Label("Add to Setlist", systemImage: "text.badge.plus")
                }
                .help("Add to “\(model.setlistTitle)”, after the current song")
            }
        }
    }
}

// MARK: - Preset editor

struct PresetEditorView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.sidebarTab == .library, model.libraryIDs.count > 1 {
            MultiPresetView()
        } else if let p = model.editingPreset {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            FilteredTextField(
                                text: Binding(get: { p.name }, set: { v in model.updateSelected { $0.name = Preset.clampName(v) } }),
                                placeholder: "Preset name (max \(Preset.maxNameLength) characters)",
                                filter: { Preset.clampName($0.replacingOccurrences(of: "\n", with: " ")) },
                                font: .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .title3).pointSize),
                                resetKey: p.id)
                            HStack {
                                Text("Artist")
                                ArtistField(value: p.artist, artists: model.artists, placeholder: "No artist", resetKey: p.id,
                                            onCommit: { model.setArtist($0, for: [p.id]) })
                                    .frame(maxWidth: 280)
                            }
                            SetlistMembership(preset: p)
                            HStack {
                                Toggle("Send Program Change on recall", isOn: Binding(
                                    get: { p.programChange != nil },
                                    set: { on in model.updateSelected { $0.programChange = on ? ($0.programChange ?? 0) : nil } }))
                                if let pc = p.programChange {
                                    Stepper("PC \(pc)", value: Binding(get: { pc }, set: { v in model.updateSelected { $0.programChange = v } }), in: 0...127)
                                }
                                Spacer()
                                if model.isLive {
                                    Button("Send preset  ⌘R") { model.sendCurrent() }
                                } else {
                                    Button { model.sendCurrent() } label: {
                                        Label("Test Preset", systemImage: "paperplane")
                                    }
                                    .help("Sends every enabled parameter of this preset once, to check it works")
                                }
                            }
                            BypassButton()
                            AutoTuneWindowButton(alignment: .leading, fullWidth: true)
                        }
                        .padding(4)
                    }

                    GroupBox("Auto-Tune parameters") {
                        // One grid, so the disabled parameters line up with the enabled ones.
                        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                            ForEach(model.config.params.filter(\.enabled)) { def in ParamRow(def: def) }
                            let disabled = model.config.params.filter { !$0.enabled }
                            if !disabled.isEmpty {
                                Toggle("Show \(disabled.count) disabled parameters (enable them in CC Map)", isOn: Binding(
                                    get: { model.showDisabledParams }, set: { model.showDisabledParams = $0 }))
                                    .toggleStyle(.checkbox).controlSize(.small).foregroundStyle(.secondary)
                                    .padding(.vertical, 2)
                                if model.showDisabledParams {
                                    ForEach(disabled) { def in ParamRow(def: def) }
                                }
                            }
                        }
                        .padding(4)
                    }

                    GroupBox {
                        LimitedTextEditor(
                            text: Binding(get: { p.notes }, set: { v in model.updateSelected { $0.notes = Preset.clampNotes(v) } }),
                            limit: Preset.maxNotesLength)
                            .padding(6)
                            .background(Color(nsColor: .textBackgroundColor))
                            .overlay(alignment: .topLeading) {
                                if p.notes.isEmpty {
                                    Text("Write notes for this preset…")
                                        .foregroundStyle(.tertiary)
                                        .padding(.horizontal, 11).padding(.vertical, 6)
                                        .allowsHitTesting(false)
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
                            .frame(minHeight: 100)
                            .padding(4)
                    } label: {
                        HStack {
                            Text("Notes")
                            Spacer()
                            Text("\(p.notes.count) / \(Preset.maxNotesLength)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(p.notes.count >= Preset.maxNotesLength ? .red : .secondary)
                                .padding(.trailing, 8)
                        }
                    }
                }
                .padding(12)
            }
        } else {
            Group {
                if model.sidebarTab == .library {
                    ContentUnavailableView("No preset selected", systemImage: "slider.horizontal.3",
                                           description: Text("Select a preset in All Presets, or create one with +."))
                } else if model.currentSetlist == nil {
                    ContentUnavailableView("Start with a setlist", systemImage: "music.note.list",
                                           description: Text("Create a new Setlist (⌘N)"))
                } else {
                    ContentUnavailableView(model.presets.isEmpty ? "No songs in this setlist" : "No song selected",
                                           systemImage: "slider.horizontal.3",
                                           description: Text("Add presets to the setlist with Add (⇧⌘A), or edit any preset in All Presets."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Under the preset name: which setlists use this preset (edits apply to all of them).
private struct SetlistMembership: View {
    @Environment(AppModel.self) private var model
    let preset: Preset

    var body: some View {
        let used = model.setlists(containing: preset.id)
        HStack(spacing: 6) {
            Image(systemName: "music.note.list").foregroundStyle(.secondary)
            Text(used.isEmpty ? "Not in any setlist" : "In \(used.map { "“\($0)”" }.joined(separator: ", "))")
                .foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.tail)
                .help(used.count > 1 ? "Changes to this preset apply in every setlist it's in" : "")
            Spacer()
            if let name = model.currentSetlist, !model.isInCurrentSetlist(preset.id) {
                Button("Add to “\(name)”") { model.addToSetlist([preset.id], after: model.selectedID) }
                    .controlSize(.small)
            }
        }
        .font(.callout)
    }
}

struct ParamRow: View {
    @Environment(AppModel.self) private var model
    let def: ParamDef

    var body: some View {
        let value = Binding<Double>(get: { model.value(def) }, set: { model.setValue(def, $0) })
        GridRow {
            Text(def.name)
                .foregroundStyle(def.enabled ? .primary : .tertiary)
            Group {
                switch def.kind {
                case .continuous:
                    Slider(value: value, in: def.min...def.max).controlSize(.small)
                case .discrete:
                    Picker("", selection: Binding<Int>(get: { Int(model.value(def)) }, set: { model.setValue(def, Double($0)) })) {
                        ForEach(def.options.indices, id: \.self) { Text(def.options[$0]).tag($0) }
                    }
                    .labelsHidden()
                case .toggle:
                    Toggle("", isOn: Binding(get: { model.value(def) >= 0.5 }, set: { model.setValue(def, $0 ? 1 : 0) }))
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(minWidth: 110)
            Group {
                if def.kind == .continuous {
                    HStack(spacing: 4) {
                        NumberField(value: value, decimals: def.decimals).frame(width: 56)
                        Text(def.unit).foregroundStyle(.secondary)
                    }
                } else {
                    Color.clear.frame(width: 1, height: 1)
                }
            }
            .frame(width: 100, alignment: .leading)
            Text(def.enabled ? "CC\(def.cc)" : "off")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
        }
        .disabled(!def.enabled)
    }
}

/// Plain numeric text field (commits on Return / focus loss).
struct NumberField: View {
    @Binding var value: Double
    var decimals: Int = 0

    var body: some View {
        TextField("", value: $value, format: .number.precision(.fractionLength(decimals)).grouping(.never))
            .multilineTextAlignment(.trailing)
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
    }
}

/// Digits-only integer field: max 3 characters (or fewer if the range is smaller, e.g. 1–16 → 2),
/// clamped to `range`. Can be emptied while typing; reverts to the current value when editing ends.
struct IntField: View {
    @Binding var value: Int
    var range: ClosedRange<Int>
    var width: CGFloat = 40

    /// Keeps only ASCII digits 0–9 (rejects letters, signs, spaces, "٣" etc.) and caps the length.
    static func sanitize(_ s: String, maxDigits: Int) -> String {
        String(s.filter { $0.isASCII && $0.isNumber }.prefix(maxDigits))
    }

    var body: some View {
        let maxDigits = min(3, String(range.upperBound).count)
        FilteredTextField(
            text: Binding(get: { String(value) },
                          set: { if let v = Int($0) { value = min(max(v, range.lowerBound), range.upperBound) } }),
            filter: { IntField.sanitize($0, maxDigits: maxDigits) },
            font: .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
            alignment: .right,
            controlSize: .small)
            .frame(width: width)
    }
}

/// Plain-text editor that refuses input beyond `limit` characters. A paste is cut to whatever
/// still fits. (SwiftUI's TextEditor can't reliably reject input — the extra text stays visible.)
struct LimitedTextEditor: NSViewRepresentable {
    @Binding var text: String
    var limit: Int

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let tv = scroll.documentView as! NSTextView
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.font = .systemFont(ofSize: NSFont.systemFontSize)
        tv.textColor = .textColor
        tv.textContainerInset = NSSize(width: 0, height: 0)
        tv.textContainer?.lineFragmentPadding = 5
        tv.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NSTextView else { return }
        if tv.string != text { tv.string = text }   // e.g. another preset selected
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: LimitedTextEditor
        init(_ p: LimitedTextEditor) { parent = p }

        func textView(_ tv: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            guard let repl = replacementString else { return true }   // attribute-only change
            let current = tv.string as NSString
            let result = current.replacingCharacters(in: range, with: repl)
            if result.count <= parent.limit { return true }
            // Too long: insert only the part that fits (if any), then reject the original edit.
            let room = parent.limit - (result.count - repl.count)
            if room > 0 { tv.insertText(String(repl.prefix(room)), replacementRange: range) }
            NSSound.beep()
            return false
        }

        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            if tv.string != parent.text { parent.text = tv.string }
        }
    }
}

/// NSTextField that filters every edit (typing and paste) before it reaches the binding.
/// SwiftUI's TextField can't reliably reject input: if the filtered value equals the old one,
/// the view isn't refreshed and the rejected characters stay visible.
struct FilteredTextField: NSViewRepresentable {
    @Binding var text: String
    var placeholder = ""
    var filter: (String) -> String
    var font: NSFont = .systemFont(ofSize: NSFont.systemFontSize)
    var alignment: NSTextAlignment = .left
    var controlSize: NSControl.ControlSize = .regular
    /// When this changes (e.g. a different preset is selected) the text is replaced even mid-edit.
    var resetKey: AnyHashable? = nil

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField(string: text)
        f.placeholderString = placeholder
        f.font = font
        f.alignment = alignment
        f.controlSize = controlSize
        f.bezelStyle = .roundedBezel
        f.isBezeled = true
        f.lineBreakMode = .byClipping
        f.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.delegate = context.coordinator
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.resetKey = resetKey
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        let c = context.coordinator
        c.parent = self
        let keyChanged = c.resetKey != resetKey
        c.resetKey = resetKey
        if (keyChanged || f.currentEditor() == nil) && f.stringValue != text {
            f.stringValue = text
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: FilteredTextField
        var resetKey: AnyHashable?
        init(_ p: FilteredTextField) { parent = p }

        func controlTextDidChange(_ n: Notification) {
            guard let f = n.object as? NSTextField else { return }
            let filtered = parent.filter(f.stringValue)
            if filtered != f.stringValue { f.stringValue = filtered }
            if filtered != parent.text { parent.text = filtered }
        }

        func controlTextDidEndEditing(_ n: Notification) {
            guard let f = n.object as? NSTextField else { return }
            if f.stringValue != parent.text { f.stringValue = parent.text }   // e.g. emptied number field
        }
    }
}

// MARK: - Setup (tabs are built lazily: only the visible one exists)

enum SetupTab: String, CaseIterable { case connections = "Connections", ccMap = "CC Map" }

struct SetupView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            Picker("", selection: $model.setupTab) {
                ForEach(SetupTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            Divider()
            ScrollView {
                Group {
                    switch model.setupTab {
                    case .connections: ConnectionsView()
                    case .ccMap: CCMapView()
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct ConnectionsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("Output (to UAD Console)") {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Send to", selection: Binding(get: { model.config.outputUniqueID }, set: { model.setOutput($0) })) {
                        Text("None").tag(Int32?.none)
                        ForEach(model.destinations) { d in
                            Text(d.isIAC ? "\(d.name)  (IAC)" : d.name).tag(Int32?.some(d.uniqueID))
                        }
                        if model.output == nil, let name = model.config.outputName {
                            Text("\(name) (offline)").tag(model.config.outputUniqueID)
                        }
                    }
                    if !model.hasIAC {
                        Label("No IAC Driver bus is online.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        Text("Audio MIDI Setup → Window → Show MIDI Studio → double-click IAC Driver → tick “Device is online”.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Open Audio MIDI Setup") {
                            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Audio MIDI Setup.app"))
                        }
                    }
                    if let err = model.midiError { Text(err).foregroundStyle(.red) }
                }
                .padding(4)
            }

            ConsoleLinkView()

            GroupBox("Remote inputs (controllers & IAC buses)") {
                VStack(alignment: .leading, spacing: 4) {
                    if model.remoteCandidates.isEmpty {
                        Text("No MIDI controller detected — plug one in, it appears here automatically.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.remoteCandidates) { c in
                        HStack {
                            Toggle(isOn: Binding(get: { model.isRemoteEnabled(c) }, set: { model.setRemoteEnabled(c, $0) })) {
                                Text(c.name)
                            }
                            .toggleStyle(.checkbox)
                            if c.isIAC { Text("IAC").font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            Image(systemName: "circle.fill").font(.caption2)
                                .foregroundStyle(model.isRemoteEnabled(c) ? .green : .secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            GroupBox("Remote mapping") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(RemoteAction.allCases) { a in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(a.label).lineLimit(1)
                                Spacer()
                                Text(model.config.mappings[a.rawValue]?.label ?? "not mapped")
                                    .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                            }
                            HStack(spacing: 6) {
                                Picker("", selection: Binding(get: { model.behavior(for: a) }, set: { model.setBehavior($0, for: a) })) {
                                    ForEach(TriggerBehavior.allCases, id: \.self) { Text($0.label).tag($0) }
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .fixedSize()
                                .help("Momentary: acts on press, release ignored. Toggle: for latching buttons — every press acts" +
                                      (a == .toggleBypass ? "; button on = bypassed, off = active." : a == .openAutoTune ? "; button on = window shown, off = hidden." : "."))
                                Spacer()
                                if model.learning == a {
                                    Button("Cancel") { model.learning = nil }.tint(.orange)
                                } else {
                                    Button("Learn") { model.learning = a }
                                }
                                Button { model.clearMapping(a) } label: { Image(systemName: "xmark") }
                                    .buttonStyle(.borderless)
                                    .disabled(model.config.mappings[a.rawValue] == nil)
                                    .help("Clear mapping")
                            }
                            .controlSize(.small)
                        }
                        .padding(.vertical, 2)
                        if a != RemoteAction.allCases.last { Divider() }
                    }
                    if let a = model.learning {
                        Text("Press a button / key on your controller for “\(a.label)”…")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                .padding(4)
            }

            GroupBox("Test send (raw CC)") {
                HStack(spacing: 6) {
                    Text("CC"); IntField(value: $model.testCC, range: 0...127)
                    Text("Value"); IntField(value: $model.testValue, range: 0...127)
                    Text("Ch"); IntField(value: $model.testChannel, range: 1...16, width: 32)
                    Spacer()
                    Button("Send") { model.sendRaw(cc: model.testCC, value: model.testValue, channel: model.testChannel) }
                }
                .padding(4)
            }
        }
    }
}

struct CCMapView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 10) {
            Text("Enter the same CC numbers in Auto-Tune › Preferences › MIDI Control Assignments, and set its MIDI Input Channel to match (or Omni).")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("MIDI Channel")
                Picker("", selection: Binding(get: { model.paramChannel }, set: { model.setParamChannel($0) })) {
                    ForEach(1...16, id: \.self) { Text("\($0)").tag($0) }
                }
                .labelsHidden()
                .frame(width: 70)
                Spacer()
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
                GridRow {
                    Text("Send").font(.caption).foregroundStyle(.secondary)
                    Text("Parameter").font(.caption).foregroundStyle(.secondary)
                    Text("CC").font(.caption).foregroundStyle(.secondary)
                }
                let ordered = ParamDef.inPluginOrder(model.config.params)
                ForEach(ordered.mappable) { row($0) }
                if !ordered.other.isEmpty {
                    GridRow {
                        Text("Not in Auto-Tune's MIDI Control Assignments — the plug-in ignores these CCs")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .gridCellColumns(3)
                            .padding(.top, 6)
                    }
                    ForEach(ordered.other) { row($0) }
                }
            }
            Divider()
            HStack {
                Text("Program Change channel")
                IntField(value: Binding(get: { model.config.programChangeChannel },
                                        set: { model.config.programChangeChannel = $0; model.scheduleSave() }),
                         range: 1...16, width: 32)
            }
            HStack {
                Button("Reset CC map") { model.resetParamMap() }
                Spacer()
                Button("Show data folder") { model.revealDataFolder() }
            }
            Text("Advanced: option lists, ranges and explicit per-option CC values (optionValues) can be edited in config.json while the app is closed.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ def: ParamDef) -> some View {
        GridRow {
            Toggle("", isOn: Binding(get: { def.enabled }, set: { v in model.updateParam(def.id) { $0.enabled = v } }))
                .labelsHidden()
            Text(def.name)
            IntField(value: Binding(get: { def.cc }, set: { v in model.updateParam(def.id) { $0.cc = v } }), range: 0...127)
        }
    }
}

// MARK: - Auto-Tune bypass

struct BypassButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let status = model.bypassStatus
        HStack(spacing: 10) {
            Button { model.toggleBypass() } label: {
                Label(title(status), systemImage: "power")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(tint(status))
            .disabled(status == .unavailable)
            .help("Toggles the Bypass switch inside Auto-Tune via UAD Console (⌘B)")
        }
        if status == .unavailable {
            Text(model.consoleState == .connected
                 ? "No Auto-Tune instance selected — see Connections › UAD Console."
                 : "UAD Console not reachable — bypass needs UAD Console running on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func title(_ s: AppModel.BypassStatus) -> String {
        switch s {
        case .unavailable: return "Auto-Tune Bypass (unavailable)"
        case .active: return "Auto-Tune ACTIVE — click to bypass  ⌘B"
        case .bypassed: return "Auto-Tune BYPASSED — click to activate  ⌘B"
        case .mixed: return "Auto-Tune bypass MIXED — click to bypass all  ⌘B"
        }
    }

    private func tint(_ s: AppModel.BypassStatus) -> Color {
        switch s {
        case .unavailable: return .gray
        case .active: return .green
        case .bypassed: return .red
        case .mixed: return .orange
        }
    }
}

/// Shows / hides Auto-Tune's plug-in window in UAD Console (⌘U). Used in both PRESET and SHOW mode.
/// The label follows the real window state (polled), also when the window is closed in Console.
struct AutoTuneWindowButton: View {
    @Environment(AppModel.self) private var model
    var alignment: HorizontalAlignment = .leading
    var fullWidth = false

    var body: some View {
        let open = model.autoTuneWindowOpen
        VStack(alignment: alignment, spacing: 4) {
            Button { model.toggleAutoTuneWindow() } label: {
                Label(open ? "Hide Auto-Tune Window" : "Show Auto-Tune Window",
                      systemImage: open ? "eye.slash" : "macwindow")
                    .frame(maxWidth: fullWidth ? .infinity : nil)
            }
            .controlSize(.large)
            .disabled(model.bypassStatus == .unavailable)
            .help("Shows or hides the Auto-Tune plug-in window in UAD Console (⌘U)")
            if let problem = model.autoTuneWindowProblem {
                HStack(spacing: 6) {
                    Text(problem.text).font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    if !model.accessibilityTrusted {
                        Button("Open Settings") { ConsoleWindowOpener.openAccessibilitySettings() }
                            .controlSize(.small)
                    }
                }
            }
        }
    }
}

struct ConsoleLinkView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GroupBox("UAD Console · Auto-Tune bypass") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "circle.fill")
                        .foregroundStyle(model.consoleState == .connected ? .green : model.consoleState == .connecting ? .yellow : .red)
                    Text(model.consoleState == .connected ? "Connected to mixer engine (localhost:4710)"
                         : model.consoleState == .connecting ? "Connecting…" : "UAD Console not running — retrying")
                    Spacer()
                    Button("Rescan") { model.rescanConsole() }.disabled(model.consoleState != .connected)
                }
                if model.consoleState == .connected && model.autoTunes.isEmpty {
                    Text("No Auto-Tune plug-in found in the current Console session.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(model.autoTunes) { inst in
                    HStack {
                        Toggle(isOn: Binding(get: { model.isBypassTarget(inst) }, set: { model.setBypassTarget(inst, $0) })) {
                            Text(inst.label).foregroundStyle(inst.deviceOnline ? .primary : .secondary)
                        }
                        .toggleStyle(.checkbox)
                        if !inst.deviceOnline { Text("offline").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if let on = model.bypassStates[inst.bypassPath] {
                            Text(on ? "BYPASSED" : "active")
                                .font(.caption.monospaced())
                                .foregroundStyle(on ? .red : .green)
                        }
                    }
                }
            }
            .padding(4)
        }
    }
}

// MARK: - Monitor

/// One-line bar shown in place of the MIDI Monitor while it is collapsed.
struct MonitorCollapsedBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            Text("MIDI Monitor").font(.headline)
            Text("hidden · \(model.log.count) line\(model.log.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button { model.showMonitor = true } label: { Label("Show", systemImage: "chevron.up") }
                .buttonStyle(.borderless)
                .help("Show MIDI Monitor (⇧⌘M)")
        }
        .controlSize(.small)
        .padding(.horizontal, 8).padding(.vertical, 6)
    }
}

struct MonitorView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("MIDI Monitor").font(.headline).lineLimit(1).fixedSize()
                ViewThatFits(in: .horizontal) {   // the destination name, left out when there's no room for it
                    Text(model.output.map { "→ \($0.name)" } ?? "→ no output")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Color.clear.frame(width: 0, height: 0)
                }
                .layoutPriority(-1)
                Spacer(minLength: 4)
                Group {
                    Toggle("IN", isOn: $model.config.showIncoming).help("Show messages from controllers")
                    Toggle("Bus echo", isOn: $model.config.showBusEcho).help("Listen on IAC buses and show what actually passes through them")
                    Toggle("Follow", isOn: $model.followLog)
                    Toggle("Pause", isOn: $model.monitorPaused)
                }
                .lineLimit(1)
                .fixedSize()
                Button { model.clearLog() } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Clear")
                Button { model.showMonitor = false } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.borderless).help("Hide MIDI Monitor (⇧⌘M)")
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .padding(.horizontal, 8).padding(.vertical, 6)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(model.log) { line in
                            Text("\(line.time)  \(line.dir.rawValue)  \(line.text)")
                                .foregroundStyle(color(line.dir))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(line.id)
                        }
                    }
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(6)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .task {   // opened: start at the newest line; again once the pane has its final height
                    for _ in 0..<3 {
                        if model.followLog, let id = model.log.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
                .onChange(of: model.log.last?.id) { _, id in
                    if model.followLog, let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
        }
        .onChange(of: model.config.showIncoming) { model.scheduleSave() }
        .onChange(of: model.config.showBusEcho) { model.scheduleSave() }
    }

    private func color(_ d: LogLine.Dir) -> Color {
        switch d {
        case .out: return .primary
        case .inp: return .blue
        case .bus: return .purple
        case .uac: return .orange
        case .sys: return .secondary
        }
    }
}
