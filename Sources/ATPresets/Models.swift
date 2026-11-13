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
    /// Defaults modelled on Auto-Tune Realtime Advanced (UAD). CC numbers are placeholders
    /// in the MIDI "undefined" ranges — enter the same numbers in Auto-Tune's Preferences.
    static let autoTuneDefaults: [ParamDef] = [
        ParamDef(id: "inputType", name: "Input Type", kind: .discrete, defaultValue: 1,
                 options: ["Soprano", "Alto/Tenor", "Low Male", "Instrument"], cc: 20),
        ParamDef(id: "key", name: "Key", kind: .discrete, defaultValue: 0,
                 options: ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"], cc: 21),
        ParamDef(id: "scale", name: "Scale", kind: .discrete, defaultValue: 1,
                 options: ["Chromatic", "Major", "Minor"], cc: 22),
        ParamDef(id: "retuneSpeed", name: "Retune Speed", kind: .continuous, min: 0, max: 400, defaultValue: 20, unit: "ms", cc: 23),
        ParamDef(id: "humanize", name: "Humanize", kind: .continuous, min: 0, max: 100, defaultValue: 0, cc: 24),
        ParamDef(id: "flexTune", name: "Flex-Tune", kind: .continuous, min: 0, max: 100, defaultValue: 0, cc: 25),
        ParamDef(id: "naturalVibrato", name: "Natural Vibrato", kind: .continuous, min: -12, max: 12, defaultValue: 0, unit: "dB", decimals: 1, cc: 26),
        ParamDef(id: "classicMode", name: "Classic Mode", kind: .toggle, max: 1, cc: 27),
        ParamDef(id: "detune", name: "Detune", kind: .continuous, min: -100, max: 100, defaultValue: 0, unit: "cents", cc: 28),
        ParamDef(id: "tracking", name: "Tracking", kind: .continuous, min: 0, max: 100, defaultValue: 50, cc: 29),
        ParamDef(id: "ignoreVibrato", name: "Targeting Ignores Vibrato", kind: .toggle, max: 1, cc: 30),
        // Create Vibrato (Advanced View) — disabled by default
        ParamDef(id: "vibShape", name: "Vibrato Shape", kind: .discrete, defaultValue: 0,
                 options: ["No Vibrato", "Sine", "Square", "Sawtooth"], cc: 85, enabled: false),
        ParamDef(id: "vibRate", name: "Vibrato Rate", kind: .continuous, min: 0.1, max: 10, defaultValue: 5.5, unit: "Hz", decimals: 1, cc: 86, enabled: false),
        ParamDef(id: "vibOnsetDelay", name: "Onset Delay", kind: .continuous, min: 0, max: 1000, defaultValue: 500, unit: "ms", cc: 87, enabled: false),
        ParamDef(id: "vibOnsetRate", name: "Onset Rate", kind: .continuous, min: 0, max: 1000, defaultValue: 500, unit: "ms", cc: 88, enabled: false),
        ParamDef(id: "vibVariation", name: "Variation", kind: .continuous, min: 0, max: 100, defaultValue: 0, cc: 89, enabled: false),
        ParamDef(id: "vibPitch", name: "Pitch Amount", kind: .continuous, min: 0, max: 100, defaultValue: 0, unit: "cents", cc: 90, enabled: false),
        ParamDef(id: "vibAmplitude", name: "Amplitude Amount", kind: .continuous, min: 0, max: 100, defaultValue: 0, cc: 102, enabled: false),
        ParamDef(id: "vibFormant", name: "Formant Amount", kind: .continuous, min: 0, max: 100, defaultValue: 0, cc: 103, enabled: false),
    ]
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

    var id = UUID()
    var name: String
    var notes: String = ""
    var values: [String: Double] = [:]
    /// Optional Program Change sent before the CCs on recall (e.g. to switch a Console scene).
    var programChange: Int? = nil

    static func fromDefaults(_ name: String, params: [ParamDef]) -> Preset {
        Preset(name: name, values: Dictionary(uniqueKeysWithValues: params.map { ($0.id, $0.defaultValue) }))
    }
}

// MARK: - Remote control

enum RemoteAction: String, Codable, CaseIterable, Identifiable {
    case previous, next, resend, first, toggleBypass
    var id: String { rawValue }
    var label: String {
        switch self {
        case .previous: return "Previous preset"
        case .next: return "Next preset"
        case .resend: return "Resend current preset"
        case .first: return "Go to first preset"
        case .toggleBypass: return "Toggle Auto-Tune bypass"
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
    /// Name of the saved setlist the working preset list belongs to (nil = untitled).
    var currentSetlist: String? = nil
    /// Per RemoteAction.rawValue; missing = momentary. Kept separately so it survives re-learning.
    var remoteBehaviors: [String: TriggerBehavior]? = nil
    /// Names of MIDI sources the user switched off for remote control.
    var remoteDisabledSources: [String]? = nil
}

struct PresetLibrary: Codable {
    var presets: [Preset]
    var selectedID: UUID?
}

/// A saved setlist file: Application Support/ATPresets/Setlists/<name>.json
struct SetlistFile: Codable {
    var name: String
    var presets: [Preset]
    var selectedID: UUID?
    var savedAt: Date?

    static let maxNameLength = 40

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

// MARK: - MIDI message

struct MIDIMsg: Hashable {
    var status: UInt8
    var d1: UInt8
    var d2: UInt8

    var type: UInt8 { status & 0xF0 }
    var channel: Int { Int(status & 0x0F) + 1 }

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
