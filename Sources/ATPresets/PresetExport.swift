import Foundation
import UniformTypeIdentifiers

// MARK: - Artists

/// Which artist's presets a list shows.
enum ArtistFilter: Hashable {
    case all
    /// Presets without an artist.
    case unassigned
    case artist(String)

    func includes(_ p: Preset) -> Bool {
        switch self {
        case .all: return true
        case .unassigned: return p.artist.isEmpty
        case .artist(let a): return Preset.sameArtist(p.artist, a)
        }
    }

    /// The artist a preset created while this filter is on gets.
    var artistName: String? { if case .artist(let a) = self { return a } else { return nil } }
}

// MARK: - Export file (.atpresets)

/// One file with presets and, optionally, setlists of them: to back up, or to move to another Mac.
/// Self-contained: every preset a setlist lists is in `presets`. Settings that belong to this Mac
/// (CC map, MIDI output, remote mapping) are not in it.
struct PresetExportFile: Codable {
    static let fileExtension = "atpresets"
    static var contentType: UTType { UTType(filenameExtension: fileExtension) ?? .json }

    struct Setlist: Codable, Equatable {
        var name: String
        var presetIDs: [UUID]
    }

    enum ReadError: LocalizedError {
        case notAnExport, newerVersion
        var errorDescription: String? {
            switch self {
            case .notAnExport: return "This isn't an ATPresets export, or the file is damaged."
            case .newerVersion: return "This file was exported by a newer version of ATPresets. Update ATPresets to import it."
            }
        }
    }

    var app = "ATPresets"
    var format = PresetFormat.current
    var exportedAt = Date()
    var presets: [Preset]
    var setlists: [Setlist] = []

    func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
        return try e.encode(self)
    }

    static func decode(_ data: Data) throws -> PresetExportFile {
        struct Header: Decodable { var app: String; var format: Int }
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        guard let h = try? d.decode(Header.self, from: data), h.app == "ATPresets" else { throw ReadError.notAnExport }
        guard h.format <= PresetFormat.current else { throw ReadError.newerVersion }
        guard var file = try? d.decode(PresetExportFile.self, from: data) else { throw ReadError.notAnExport }
        var seen = Set<UUID>()
        file.presets = file.presets.filter { seen.insert($0.id).inserted }.map { p in
            var p = p.limited()
            // The file may come from anywhere: keep numbers within what the app can handle.
            p.values = p.values.mapValues { min(max($0, -1e6), 1e6) }
            p.programChange = p.programChange.map { min(max($0, 0), 127) }
            return p
        }
        return file
    }
}

// MARK: - Importing an export file (pure, unit-tested)

enum PresetImportMerge {
    /// What to do with a preset (or setlist) that is already here but different.
    enum Mode { case keepBoth, replace }

    struct Result {
        var library: [Preset]
        /// New or changed setlists only, in the file's order.
        var setlists: [(name: String, ids: [UUID])] = []
        var added = 0, replaced = 0, unchanged = 0, replacedSetlists = 0
        /// Presets / setlists already here in another version: when there are any, the user chooses the mode.
        var presetConflicts = 0, setlistConflicts = 0
        var hasConflicts: Bool { presetConflicts + setlistConflicts > 0 }
    }

    /// Adds the file's presets and setlists to what's here. Nothing that isn't in the file is touched.
    /// The same preset is recognised by its id, or by having exactly the same contents, so importing
    /// a file twice adds nothing the second time.
    static func merge(_ file: PresetExportFile, library: [Preset], setlists: [String: [UUID]],
                      takenNames: [String], mode: Mode) -> Result {
        var r = Result(library: library)
        let position = Dictionary(library.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Presets the file refers to by id are spoken for; others can be matched by contents, once each.
        var used = Set(file.presets.map(\.id)).intersection(position.keys)
        var newID: [UUID: UUID] = [:]
        func sameContents(_ p: Preset) -> Preset? {
            library.first { l in l.name == p.name && !used.contains(l.id) && l.contents == p.contents }
        }
        for p in file.presets {
            if let i = position[p.id] {
                if library[i] == p { newID[p.id] = p.id; r.unchanged += 1; continue }
                if let twin = sameContents(p) {      // the "both" of an earlier import
                    used.insert(twin.id); newID[p.id] = twin.id; r.unchanged += 1; continue
                }
                r.presetConflicts += 1
                switch mode {
                case .replace:
                    r.library[i] = p; newID[p.id] = p.id; r.replaced += 1
                case .keepBoth:
                    var copy = p; copy.id = UUID()
                    r.library.append(copy); newID[p.id] = copy.id; r.added += 1
                }
            } else if let twin = sameContents(p) {
                used.insert(twin.id); newID[p.id] = twin.id; r.unchanged += 1
            } else {
                r.library.append(p); newID[p.id] = p.id; r.added += 1
            }
        }

        var taken = takenNames
        for s in file.setlists {
            var seen = Set<UUID>()
            let ids = s.presetIDs.compactMap { newID[$0] }.filter { seen.insert($0).inserted }
            let name = SetlistFile.sanitizeName(s.name) ?? "Imported setlist"
            if let here = setlists.keys.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }),
               !r.setlists.contains(where: { $0.name == here }) {
                if setlists[here] == ids { continue }
                r.setlistConflicts += 1
                if mode == .replace { r.setlists.append((here, ids)); r.replacedSetlists += 1; continue }
                // Already added by an earlier "Keep Both" of the same file.
                let copies = setlists.filter { $0.key.lowercased().hasPrefix(name.lowercased() + " ") && $0.value == ids }
                if !copies.isEmpty { r.setlistConflicts -= 1; continue }
            }
            let free = SetlistFile.uniqueName(name, taken: taken)
            taken.append(free)
            r.setlists.append((free, ids))
        }
        return r
    }
}

/// An export file waiting for the user's choice: some of it is already here in another version.
struct PendingPresetImport {
    var fileName: String
    var file: PresetExportFile
    var presetConflicts: Int
    var setlistConflicts: Int

    var message: String {
        var parts: [String] = []
        if presetConflicts > 0 { parts.append("\(presetConflicts) preset\(presetConflicts == 1 ? "" : "s")") }
        if setlistConflicts > 0 { parts.append("\(setlistConflicts) setlist\(setlistConflicts == 1 ? "" : "s")") }
        return "You already have \(parts.joined(separator: " and ")) from “\(fileName)” in another version.\n\nKeep Both adds the file's versions next to yours. Replace Mine overwrites yours (a backup is made first)."
    }
}
