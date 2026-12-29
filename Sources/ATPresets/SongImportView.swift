import SwiftUI

/// Review sheet for an imported song list: check / fix names and keys, then create the presets.
/// All state lives in `model.importReview` (no @State — its macro isn't available with the CLT).
struct SongImportView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let imp = model.importReview {
            VStack(alignment: .leading, spacing: 0) {
                header(imp)
                Divider()
                ScrollView {
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                        GridRow {
                            Toggle("", isOn: allIncluded).labelsHidden().toggleStyle(.checkbox)
                                .help("Select all / none")
                            Text("Song (preset name)").font(.caption).foregroundStyle(.secondary)
                            Text("Key").font(.caption).foregroundStyle(.secondary)
                            Text("Scale").font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(imp.songs) { song in
                            SongImportRow(id: song.id)
                        }
                    }
                    .padding(14)
                }
                Divider()
                footer(imp)
            }
            .frame(minWidth: 680, idealWidth: 720, minHeight: 460, idealHeight: 620)
        }
    }

    private var allIncluded: Binding<Bool> {
        Binding(get: { model.importReview?.songs.allSatisfy(\.include) ?? false },
                set: { on in
                    guard model.importReview != nil else { return }
                    for i in model.importReview!.songs.indices { model.importReview!.songs[i].include = on }
                })
    }

    private func header(_ imp: SongImport) -> some View {
        let keyed = imp.songs.filter { $0.key != nil }.count
        return VStack(alignment: .leading, spacing: 4) {
            Text("Import songs from “\(imp.fileName)”").font(.title3.weight(.semibold))
            Text("\(imp.songs.count) lines found, \(keyed) with a key. Untick anything that isn't a song, and fix names or keys before importing. Songs you already have a preset for (same name, artist and key) use that preset.")
                .foregroundStyle(.secondary)
            if imp.usedOCR {
                Label("Read with text recognition (photo or scan) — please double-check the names and keys.",
                      systemImage: "text.viewfinder")
                    .font(.callout).foregroundStyle(.orange)
            }
        }
        .padding(14)
    }

    private func footer(_ imp: SongImport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Artist")
                ArtistField(value: imp.artist, artists: model.artists, placeholder: "Whose songs are these? (optional)",
                            resetKey: imp.id,
                            onCommit: { model.updateImport(artist: $0); return model.importReview?.artist ?? "" })
                    .frame(width: 280)
                Text("Set for every new preset").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 18) {
                Picker("Import into", selection: Binding(get: { model.importReview?.target ?? .newSetlist },
                                                         set: { model.updateImport(target: $0) })) {
                    if let name = model.currentSetlist {
                        Text("“\(name)” (add at the end)").tag(ImportTarget.currentSetlist)
                    }
                    Text("New setlist “\(model.importSetlistName(imp.fileName))”").tag(ImportTarget.newSetlist)
                    Text("All Presets only").tag(ImportTarget.libraryOnly)
                }
                .frame(maxWidth: 400, alignment: .leading)   // a long setlist name is cut off in the menu, not at the sheet's edge
                Picker("Other settings from", selection: Binding(get: { model.importReview?.templateID },
                                                                 set: { model.importReview?.templateID = $0 })) {
                    Text("Defaults").tag(UUID?.none)
                    if let p = model.editingPreset {
                        Text("“\(p.name.isEmpty ? "Untitled" : p.name)”").tag(UUID?.some(p.id))
                    }
                }
                .fixedSize()
                .help("Retune speed, humanize and the other Auto-Tune settings each new preset starts with")
            }
            HStack {
                Spacer()
                Button("Cancel") { model.cancelImport() }
                    .keyboardShortcut(.cancelAction)
                Button("Import \(imp.includedCount) Song\(imp.includedCount == 1 ? "" : "s")") { SetlistUI.confirmImport(model) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(imp.includedCount == 0)
                    .fixedSize()
            }
        }
        .padding(14)
    }
}

/// One editable line of the import review.
private struct SongImportRow: View {
    @Environment(AppModel.self) private var model
    let id: UUID

    private var index: Int? { model.importReview?.songs.firstIndex { $0.id == id } }

    private func binding<T>(_ kp: WritableKeyPath<ImportedSong, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { index.map { model.importReview!.songs[$0][keyPath: kp] } ?? fallback },
                set: { v in if let i = index { model.importReview!.songs[i][keyPath: kp] = v } })
    }

    /// Key names as the Key parameter spells them (C, C#, D, Eb, …).
    private var keyNames: [String] {
        let opts = model.config.params.first { $0.id == "key" }?.options ?? []
        return (0..<12).map { pc in opts.first { SongListParser.pitchClass(of: $0) == pc } ?? "?" }
    }

    var body: some View {
        if let i = index, let song = model.importReview?.songs[i] {
            GridRow(alignment: .firstTextBaseline) {
                Toggle("", isOn: binding(\.include, false)).labelsHidden().toggleStyle(.checkbox)
                VStack(alignment: .leading, spacing: 2) {
                    TextField("Song name", text: Binding(get: { song.name },
                                                         set: { model.importReview!.songs[i].name = Preset.clampName($0) }))
                        .textFieldStyle(.roundedBorder)
                    HStack(spacing: 6) {
                        if model.importReview?.target == .currentSetlist, model.isInSetlist(song.name, artist: model.importReview?.artist ?? "") {
                            Text("already in this setlist").font(.caption2).foregroundStyle(.orange)
                        } else if model.existingPreset(for: song) != nil {
                            Text("uses your existing preset").font(.caption2).foregroundStyle(Color.accentColor)
                        } else if let other = model.sameNameOtherPreset(song) {
                            Text(Preset.sameArtist(other.artist, model.importReview?.artist ?? "")
                                 ? "new preset — your “\(other.name)” is in \(other.keyName(model.config.params))"
                                 : "new preset — your “\(other.name)” \(other.artist.isEmpty ? "has no artist" : "is by \(other.artist)")")
                                .font(.caption2).foregroundStyle(.orange)
                        }
                        Text(song.line).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.tail)
                    }
                }
                .frame(minWidth: 300)
                Picker("", selection: Binding(get: { song.key?.pitchClass ?? -1 },
                                              set: { pc in
                                                  model.importReview!.songs[i].key = pc < 0 ? nil
                                                      : SongKey(pitchClass: pc, minor: song.key?.minor ?? false)
                                              })) {
                    Text("—").tag(-1)
                    ForEach(0..<12, id: \.self) { Text(keyNames[$0]).tag($0) }
                }
                .labelsHidden()
                .frame(width: 70)
                Picker("", selection: Binding(get: { song.key?.minor ?? false },
                                              set: { m in if song.key != nil { model.importReview!.songs[i].key!.minor = m } })) {
                    Text("Major").tag(false)
                    Text("Minor").tag(true)
                }
                .labelsHidden()
                .frame(width: 90)
                .disabled(song.key == nil)
            }
            .opacity(song.include ? 1 : 0.5)
        }
    }
}
