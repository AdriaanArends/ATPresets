import Foundation

// MARK: - Auto-Tune parameter definitions

enum ParamKind: String, Codable {
    case continuous   // knob/slider, linearly mapped min...max -> CC 0...127
    case discrete     // menu; option index spread evenly over 0...127 (or explicit optionValues)
    case toggle       // off = 0, on = 127
}

/// One controllable Auto-Tune parameter. The CC/channel are global (they mirror the
/// "MIDI Control Assignments" you enter in Auto-Tune's Preferences), presets only store values.
struct ParamDef: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var kind: ParamKind
    var min: Double = 0
    var max: Double = 127
    var defaultValue: Double = 0
    var unit: String = ""
    var decimals: Int = 0
    var options: [String] = []
    /// Optional explicit CC value per option (discrete only). Overrides the even spread.
    var optionValues: [Int]? = nil
    var cc: Int
    var channel: Int = 1          // 1...16
    var enabled: Bool = true      // when false, never sent

    func clamp(_ v: Double) -> Double {
        switch kind {
        case .toggle: return v >= 0.5 ? 1 : 0
        case .discrete: return Double(Swift.min(Swift.max(Int(v.rounded()), 0), Swift.max(options.count - 1, 0)))
        case .continuous:
            let c = Swift.min(Swift.max(v, min), max)
            let f = pow(10.0, Double(decimals))
            return (c * f).rounded() / f
        }
    }

    func midiValue(for raw: Double) -> UInt8 {
        let v = clamp(raw)
        switch kind {
        case .toggle:
            return v >= 0.5 ? 127 : 0
        case .discrete:
            let i = Int(v)
            if let ov = optionValues, i < ov.count { return UInt8(Swift.min(Swift.max(ov[i], 0), 127)) }
            let n = options.count
            guard n > 1 else { return 0 }
            return UInt8((Double(i) * 127.0 / Double(n - 1)).rounded())
        case .continuous:
            guard max > min else { return 0 }
            return UInt8(((v - min) / (max - min) * 127.0).rounded())
        }
    }

    func message(for raw: Double) -> MIDIMsg { .cc(cc, midiValue(for: raw), channel: channel) }

    func display(_ raw: Double) -> String {
        let v = clamp(raw)
        switch kind {
        case .toggle: return v >= 0.5 ? "On" : "Off"
        case .discrete: return options.indices.contains(Int(v)) ? options[Int(v)] : "?"
        case .continuous:
            let s = String(format: "%.\(decimals)f", v)
            return unit.isEmpty ? s : "\(s) \(unit)"
        }
    }
}

extension ParamDef {
    /// Defaults modelled on Auto-Tune Realtime Advanced (UAD). The CC numbers must match the
    /// "MIDI Control Assignments" in Auto-Tune's Preferences: left column odd (1–11), right column
    /// 2–12, 14, 15. CC 13 is kept free for its "Target Notes Via MIDI", which isn't a preset value.
    static let autoTuneDefaults: [ParamDef] = [
        // Auto-Tune's own CC values per key (not an even spread over 0…127).
        ParamDef(id: "key", name: "Key", kind: .discrete, defaultValue: 0,
                 options: keyOptions, optionValues: keyValues, cc: 3),
        // Auto-Tune's Scale CC values; only the three scales a setlist needs (Auto-Tune has 29).
        ParamDef(id: "scale", name: "Scale", kind: .discrete, defaultValue: 0,
                 options: scaleOptions, optionValues: scaleValues, cc: 5),
        ParamDef(id: "retuneSpeed", name: "Retune Speed", kind: .continuous, min: 0, max: 400, defaultValue: 20, unit: "ms", cc: 1),
        ParamDef(id: "humanize", name: "Humanize", kind: .continuous, min: 0, max: 100, defaultValue: 0, cc: 9),
        ParamDef(id: "flexTune", name: "Flex-Tune", kind: .continuous, min: 0, max: 100, defaultValue: 0, cc: 7),
        ParamDef(id: "naturalVibrato", name: "Natural Vibrato", kind: .continuous, min: -12, max: 12, defaultValue: 0, unit: "dB", decimals: 1, cc: 11),
        // Create Vibrato (Advanced View) — disabled by default
        ParamDef(id: "vibShape", name: "Vibrato Shape", kind: .discrete, defaultValue: 0,
                 options: ["No Vibrato", "Sine", "Square", "Sawtooth"], cc: 2, enabled: false),
        ParamDef(id: "vibRate", name: "Vibrato Rate", kind: .continuous, min: 0.1, max: 10, defaultValue: 5.5, unit: "Hz", decimals: 1, cc: 4, enabled: false),
        ParamDef(id: "vibOnsetDelay", name: "Onset Delay", kind: .continuous, min: 0, max: 1000, defaultValue: 500, unit: "ms", cc: 8, enabled: false),
        ParamDef(id: "vibOnsetRate", name: "Onset Rate", kind: .continuous, min: 0, max: 1000, defaultValue: 500, unit: "ms", cc: 10, enabled: false),
        ParamDef(id: "vibVariation", name: "Variation", kind: .continuous, min: 0, max: 100, defaultValue: 0, cc: 6, enabled: false),
        ParamDef(id: "vibPitch", name: "Pitch Amount", kind: .continuous, min: 0, max: 100, defaultValue: 0, unit: "cents", cc: 12, enabled: false),
        ParamDef(id: "vibAmplitude", name: "Amplitude Amount", kind: .continuous, min: 0, max: 100, defaultValue: 0, cc: 14, enabled: false),
        ParamDef(id: "vibFormant", name: "Formant Amount", kind: .continuous, min: 0, max: 100, defaultValue: 0, cc: 15, enabled: false),
    ]

    /// The order of Auto-Tune's own "MIDI Control Assignments" list (left column, then right).
    /// Anything else (only possible by editing config.json) is listed after these.
    static let pluginOrder = ["retuneSpeed", "key", "scale", "flexTune", "humanize", "naturalVibrato",
                              "vibShape", "vibRate", "vibVariation", "vibOnsetDelay", "vibOnsetRate",
                              "vibPitch", "vibAmplitude", "vibFormant"]

    /// `params` in the plug-in's order, then the ones Auto-Tune can't map (in their own order).
    static func inPluginOrder(_ params: [ParamDef]) -> (mappable: [ParamDef], other: [ParamDef]) {
        let mappable = params.filter { pluginOrder.contains($0.id) }
            .sorted { pluginOrder.firstIndex(of: $0.id)! < pluginOrder.firstIndex(of: $1.id)! }
        return (mappable, params.filter { !pluginOrder.contains($0.id) })
    }

    static let keyOptions = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
    static let keyValues = [0, 13, 25, 38, 50, 63, 76, 88, 101, 113, 126, 127]
    static let scaleOptions = ["Major", "Minor", "Chromatic"]
    static let scaleValues = [0, 5, 10]

    /// Scale as ATPresets 1.1 and earlier defined it: menu index spread over 0…127 (wrong for Auto-Tune).
    static let legacyScaleOptions = ["Chromatic", "Major", "Minor"]

    /// Parameters older versions had that Auto-Tune can't control over MIDI (not in its
    /// MIDI Control Assignments), so they were never useful. Removed from saved settings.
    static let removedIDs: Set<String> = ["inputType", "classicMode", "detune", "tracking", "ignoreVibrato"]

    /// Brings saved parameter definitions from older versions up to date: drops `removedIDs`, and
    /// gives Key / Scale Auto-Tune's real CC values, keeping each one's CC, channel and on/off.
    /// Key / Scale definitions edited by hand are left alone. Returns true when it changed something.
    static func migrateParamDefs(_ params: inout [ParamDef]) -> Bool {
        let before = params.count
        params.removeAll { removedIDs.contains($0.id) }
        var changed = params.count != before
        if let i = params.firstIndex(where: { $0.id == "key" }),
           params[i].options == keyOptions, params[i].optionValues == nil {
            params[i].optionValues = keyValues
            changed = true
        }
        if let i = params.firstIndex(where: { $0.id == "scale" }),
           // 1.1: Chromatic/Major/Minor spread over 0…127. Interim build: Major/Minor = 0/1.
           (params[i].options == legacyScaleOptions && params[i].optionValues == nil)
            || (params[i].options == ["Major", "Minor"] && params[i].optionValues == [0, 1]),
           var new = autoTuneDefaults.first(where: { $0.id == "scale" }) {
            new.cc = params[i].cc; new.channel = params[i].channel; new.enabled = params[i].enabled
            params[i] = new
            changed = true
        }
        return changed
    }
}

// MARK: - Mode

enum AppMode: String, Codable, CaseIterable {
    /// Editing: parameter changes and preset switching send nothing; "Test" sends the preset once.
    case preset
    /// Live: parameter changes are sent immediately and switching presets sends the whole preset.
    case show
}

// MARK: - Presets

struct Preset: Codable, Identifiable, Hashable {
    static let maxNameLength = 40
    static func clampName(_ s: String) -> String { String(s.prefix(maxNameLength)) }
    static let maxNotesLength = 350
    static func clampNotes(_ s: String) -> String { String(s.prefix(maxNotesLength)) }

    static let maxArtistLength = 40
    /// Trimmed, on one line and at most `maxArtistLength` characters.
    static func cleanArtist(_ s: String) -> String {
        String(s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces).prefix(maxArtistLength))
            .trimmingCharacters(in: .whitespaces)
    }
    /// Artist names are the same regardless of capitals.
    static func sameArtist(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

    var id = UUID()
    var name: String
    /// Whose song this is ("" = not set). The same song for two artists is two presets.
    var artist: String = ""
    var notes: String = ""
    var values: [String: Double] = [:]
    /// Optional Program Change sent before the CCs on recall (e.g. to switch a Console scene).
    var programChange: Int? = nil

    /// "Am", "C#", … (empty if there's no Key parameter) — the short form shown in lists and searched.
    func shortKeyName(_ params: [ParamDef]) -> String {
        let k = keyName(params)
        return k == "—" ? "" : k.replacingOccurrences(of: " Minor", with: "m").replacingOccurrences(of: " Major", with: "")
    }

    /// "A Minor", "C# Major", … from this preset's Key and Scale values ("—" if there's no Key parameter).
    func keyName(_ params: [ParamDef]) -> String {
        guard let key = params.first(where: { $0.id == "key" }) else { return "—" }
        var s = key.display(values[key.id] ?? key.defaultValue)
        if let scale = params.first(where: { $0.id == "scale" }) {
            s += " " + scale.display(values[scale.id] ?? scale.defaultValue)
        }
        return s
    }

    static func fromDefaults(_ name: String, params: [ParamDef]) -> Preset {
        Preset(name: name, values: Dictionary(uniqueKeysWithValues: params.map { ($0.id, $0.defaultValue) }))
    }
}

extension Preset {
    /// Files written before presets had an artist don't have that key.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id),
                  name: try c.decode(String.self, forKey: .name),
                  artist: try c.decodeIfPresent(String.self, forKey: .artist) ?? "",
                  notes: try c.decode(String.self, forKey: .notes),
                  values: try c.decode([String: Double].self, forKey: .values),
                  programChange: try c.decodeIfPresent(Int.self, forKey: .programChange))
    }

    /// Texts cut to the lengths the app allows (files can be edited by hand).
    func limited() -> Preset {
        var p = self
        p.name = Preset.clampName(name); p.notes = Preset.clampNotes(notes); p.artist = Preset.cleanArtist(artist)
        return p
    }

    /// Everything but the id, to recognise the same preset under another id.
    var contents: Preset { var p = self; p.id = Preset.noID; return p }
    private static let noID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
}

// MARK: - Remote control

enum RemoteAction: String, Codable, CaseIterable, Identifiable {
    case previous, next, resend, first, toggleBypass, openAutoTune
    var id: String { rawValue }
    var label: String {
        switch self {
        case .previous: return "Previous preset"
        case .next: return "Next preset"
        case .resend: return "Resend current preset"
        case .first: return "Go to first preset"
        case .toggleBypass: return "Toggle Auto-Tune bypass"
        case .openAutoTune: return "Show/hide Auto-Tune window"
        }
    }
}

/// How a mapped controller button behaves.
enum TriggerBehavior: String, Codable, CaseIterable {
    /// Button sends "on" when pressed and "off" when released: act on press, ignore release.
    case momentary
    /// Latching button that alternates on/off with each press: every press acts.
    /// For Bypass the state follows the button (on = bypassed, off = active).
    case toggle

    var label: String { self == .momentary ? "Momentary" : "Toggle" }
}

/// A controller button/key: which control it is (not its value).
struct MIDITrigger: Codable, Hashable {
    enum Kind: String, Codable { case cc, note, program }
    var kind: Kind
    var channel: Int
    var number: Int

    /// A control event: which control + whether it's an "on" (CC > 0, Note On) or "off"
    /// (CC = 0, Note Off / Note On velocity 0). Program Change is always "on".
    struct Event { let trigger: MIDITrigger; let on: Bool }

    static func event(_ m: MIDIMsg) -> Event? {
        let kind: Kind, on: Bool
        switch m.type {
        case 0xB0: kind = .cc; on = m.d2 > 0
        case 0x90: kind = .note; on = m.d2 > 0
        case 0x80: kind = .note; on = false
        case 0xC0: kind = .program; on = true
        default: return nil
        }
        return Event(trigger: MIDITrigger(kind: kind, channel: m.channel, number: Int(m.d1)), on: on)
    }

    init(kind: Kind, channel: Int, number: Int) {
        self.kind = kind; self.channel = channel; self.number = number
    }

    /// For Learn: any CC (a toggle button may send 0 first), Note On, Program Change. Note Off is ignored.
    init?(_ m: MIDIMsg) {
        guard let e = Self.event(m), e.on || e.trigger.kind == .cc else { return nil }
        self = e.trigger
    }

    var label: String {
        switch kind {
        case .cc: return "CC \(number) · ch \(channel)"
        case .note: return "Note \(MIDIMsg.noteName(UInt8(number))) · ch \(channel)"
        case .program: return "PC \(number) · ch \(channel)"
        }
    }
}

// MARK: - App configuration

struct AppConfig: Codable {
    var params: [ParamDef] = ParamDef.autoTuneDefaults
    var outputUniqueID: Int32? = nil
    var outputName: String? = nil
    var mappings: [String: MIDITrigger] = [:]   // RemoteAction.rawValue -> trigger
    var programChangeChannel: Int = 1
    var showBusEcho: Bool = false
    var showIncoming: Bool = true
    /// Effect paths of the Auto-Tune instances the Bypass button controls. nil = automatic
    /// (all instances on online devices, or all instances if none is online).
    var bypassTargets: [String]? = nil
    /// Optional so older config files still decode.
    var monitorHidden: Bool? = nil
    /// MIDI Monitor in SHOW mode (separate from PRESET mode). nil = collapsed.
    var showModeMonitorShown: Bool? = nil
    /// nil (older config files) = preset mode.
    var mode: AppMode? = nil
    /// Name of the setlist SHOW mode plays (nil = none chosen yet).
    var currentSetlist: String? = nil
    /// Per RemoteAction.rawValue; missing = momentary. Kept separately so it survives re-learning.
    var remoteBehaviors: [String: TriggerBehavior]? = nil
    /// Names of MIDI sources the user switched off for remote control.
    var remoteDisabledSources: [String]? = nil
}

/// File format of presets.json and setlist files. Missing (nil) = 1.1 or earlier.
/// 2: Scale values are 0 = Major, 1 = Minor, 2 = Chromatic (was 0 = Chromatic, 1 = Major, 2 = Minor).
/// 3: presets.json is the library of all presets; a setlist file only lists preset ids (it held
///    its own copies of the presets before).
enum PresetFormat {
    static let current = 3

    /// Brings presets from an older file up to date. `scale` is the app's current Scale parameter;
    /// values are only converted when it is the standard Major/Minor/Chromatic one.
    static func upgrade(_ presets: [Preset], from format: Int?, scale: ParamDef?) -> [Preset] {
        guard (format ?? 1) < 2, scale?.options == ParamDef.scaleOptions else { return presets }
        return presets.map { p in
            var p = p
            // 1.1 indexes: 0 Chromatic, 1 Major, 2 Minor → now 0 Major, 1 Minor, 2 Chromatic.
            if let v = p.values["scale"] { p.values["scale"] = [2, 0, 1][Swift.min(Swift.max(Int(v.rounded()), 0), 2)] }
            return p
        }
    }
}

/// presets.json: every preset (All Presets). Before format 3 it was the working setlist.
struct PresetLibrary: Codable {
    var presets: [Preset]
    /// Before format 3: the selected preset of the working setlist. Unused since.
    var selectedID: UUID? = nil
    var format: Int? = PresetFormat.current
}

/// A setlist: Application Support/ATPresets/Setlists/<name>.json — the order of the songs, as ids of
/// presets in the library. Older files (format < 3) held full copies of their presets instead.
struct SetlistFile: Codable {
    var name: String
    var presetIDs: [UUID]? = nil
    /// Format < 3 only.
    var presets: [Preset]? = nil
    /// The current song, remembered per setlist.
    var selectedID: UUID?
    var savedAt: Date?
    var format: Int? = PresetFormat.current

    static let maxNameLength = 40

    /// `base`, or "base 2", "base 3", … — the first that isn't taken (compared ignoring case,
    /// as file names on macOS are). The number never pushes the name past the length limit.
    static func uniqueName(_ base: String, taken: [String]) -> String {
        let lower = Set(taken.map { $0.lowercased() })
        if !lower.contains(base.lowercased()) { return base }
        var n = 2
        while true {
            let suffix = " \(n)"
            let name = String(base.prefix(maxNameLength - suffix.count)).trimmingCharacters(in: .whitespaces) + suffix
            if !lower.contains(name.lowercased()) { return name }
            n += 1
        }
    }

    /// Trims, removes characters that are unsafe in file names, caps length. nil if nothing is left.
    static func sanitizeName(_ raw: String) -> String? {
        var s = raw.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        s = String(s.filter { !$0.isNewline && $0 != "\0" })
        s = s.trimmingCharacters(in: .whitespaces)
        while s.hasPrefix(".") { s.removeFirst() }
        s = String(s.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }
}

/// Upgrading to format 3: the presets of the old working list and of every old setlist file go
/// into one library. A preset that appears in several places unchanged is stored once; if the
/// copies differ (edited in one setlist but not another) each version is kept, so every setlist
/// still recalls exactly what it did before.
enum LibraryMerge {
    /// Adds `incoming` to `library` and returns the ids the setlist should now list, in order.
    static func merge(_ incoming: [Preset], into library: inout [Preset]) -> [UUID] {
        var ids: [UUID] = []
        for p in incoming {
            if let same = library.first(where: { $0 == p }) {
                ids.append(same.id)                       // identical copy already in the library
            } else if library.contains(where: { $0.id == p.id }) {
                var copy = p; copy.id = UUID()            // same preset, different settings: keep both
                library.append(copy); ids.append(copy.id)
            } else {
                library.append(p); ids.append(p.id)
            }
            if ids.dropLast().contains(ids.last!) { ids.removeLast() }   // a setlist lists a preset once
        }
        return ids
    }
}

// MARK: - MIDI message

/// What a message sets: one CC on one channel, or a channel's Program.
struct MIDIControl: Hashable {
    var status: UInt8
    var number: UInt8
}

struct MIDIMsg: Hashable {
    var status: UInt8
    var d1: UInt8
    var d2: UInt8

    var type: UInt8 { status & 0xF0 }
    var channel: Int { Int(status & 0x0F) + 1 }

    /// The control this message sets and the value it gives it (a Program Change has no number: d1 is the value).
    var control: MIDIControl { MIDIControl(status: status, number: type == 0xC0 ? 0 : d1) }
    var controlValue: UInt8 { type == 0xC0 ? d1 : d2 }

    static func cc(_ number: Int, _ value: UInt8, channel: Int) -> MIDIMsg {
        MIDIMsg(status: 0xB0 | UInt8((channel - 1) & 0x0F), d1: UInt8(number & 0x7F), d2: value & 0x7F)
    }
    static func program(_ number: Int, channel: Int) -> MIDIMsg {
        MIDIMsg(status: 0xC0 | UInt8((channel - 1) & 0x0F), d1: UInt8(number & 0x7F), d2: 0)
    }

    var hex: String {
        let bytes = (type == 0xC0 || type == 0xD0) ? [status, d1] : [status, d1, d2]
        return bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    var summary: String {
        let ch = String(format: "ch%-2d", channel)
        switch type {
        case 0x80: return "Note Off  \(ch) \(Self.noteName(d1)) vel \(d2)"
        case 0x90: return "Note On   \(ch) \(Self.noteName(d1)) vel \(d2)"
        case 0xA0: return "Poly AT   \(ch) \(Self.noteName(d1)) = \(d2)"
        case 0xB0: return "CC        \(ch) #\(d1) = \(d2)"
        case 0xC0: return "Prog Chg  \(ch) \(d1)"
        case 0xD0: return "Chan AT   \(ch) \(d1)"
        case 0xE0: return "PitchBend \(ch) \((Int(d2) << 7 | Int(d1)) - 8192)"
        default:   return "Status \(String(format: "%02X", status))"
        }
    }

    static func noteName(_ n: UInt8) -> String {
        let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        return "\(names[Int(n) % 12])\(Int(n) / 12 - 1)"
    }
}
