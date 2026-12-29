import Foundation
import Testing
@testable import ATPresets

private let defs = Dictionary(uniqueKeysWithValues: ParamDef.autoTuneDefaults.map { ($0.id, $0) })
private func def(_ id: String) -> ParamDef { defs[id]! }

@Suite("ParamDef — value → MIDI mapping")
struct ParamDefTests {
    @Test("continuous: min → 0, max → 127, clamps outside the range")
    func continuousEnds() {
        let retune = def("retuneSpeed")   // 0…400 ms
        #expect(retune.midiValue(for: 0) == 0)
        #expect(retune.midiValue(for: 400) == 127)
        #expect(retune.midiValue(for: 999) == 127)
        #expect(retune.midiValue(for: -50) == 0)
    }

    @Test("continuous: bipolar ranges put 0 at the centre", arguments: ["naturalVibrato"])
    func bipolarCentre(id: String) {
        #expect(def(id).midiValue(for: 0) == 64)
    }

    @Test("continuous: values are rounded to the parameter's decimals")
    func decimalsRounding() {
        let vib = def("naturalVibrato")   // 1 decimal
        #expect(vib.clamp(3.14159) == 3.1)
        #expect(vib.clamp(-3.15) == -3.2 || vib.clamp(-3.15) == -3.1)   // binary rounding of .x5 either way
        #expect(def("retuneSpeed").clamp(20.6) == 21)
    }

    @Test("continuous: a degenerate range (max == min) sends 0 instead of dividing by zero")
    func degenerateRange() {
        var d = def("humanize"); d.min = 50; d.max = 50
        #expect(d.midiValue(for: 50) == 0)
    }

    @Test("discrete: option index is spread evenly over 0…127")
    func discreteSpread() {
        let key = def("key")   // 12 options
        #expect(key.midiValue(for: 0) == 0)
        #expect(key.midiValue(for: 11) == 127)
        #expect(def("vibShape").midiValue(for: 2) == 85)   // 2 of 0…3
        #expect(key.midiValue(for: 99) == 127)          // index clamped to last option
        #expect(key.midiValue(for: -3) == 0)
    }

    @Test("discrete: explicit optionValues override the spread and are clamped to 0…127")
    func optionValues() {
        var input = def("vibShape")   // 4 options
        input.optionValues = [0, 10, 200]
        #expect(input.midiValue(for: 1) == 10)
        #expect(input.midiValue(for: 2) == 127)
        input.optionValues = [5]   // shorter than the option list → falls back to the spread
        #expect(input.midiValue(for: 3) == 127)
    }

    @Test("Key sends Auto-Tune's own CC values (TuneLive_Key_Scale_CC.txt)", arguments: zip(
        ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"],
        [0, 13, 25, 38, 50, 63, 76, 88, 101, 113, 126, 127]))
    func keyValues(name: String, cc: Int) {
        let key = def("key")
        let i = key.options.firstIndex(of: name)!
        #expect(Int(key.midiValue(for: Double(i))) == cc)
    }

    @Test("Scale offers Major, Minor and Chromatic with Auto-Tune's values 0, 5 and 10")
    func scaleValues() {
        let scale = def("scale")
        #expect(scale.options == ["Major", "Minor", "Chromatic"])
        #expect([0.0, 1, 2].map { Int(scale.midiValue(for: $0)) } == [0, 5, 10])
        #expect(scale.display(scale.defaultValue) == "Major")
    }

    @Test("discrete: a single-option or empty menu sends 0")
    func discreteTiny() {
        var d = def("scale")
        d.options = ["Only"]
        #expect(d.midiValue(for: 0) == 0)
        d.options = []
        #expect(d.clamp(5) == 0)
        #expect(d.midiValue(for: 5) == 0)
        #expect(d.display(0) == "?")
    }

    @Test("toggle: off = 0, on = 127, threshold at 0.5")
    func toggle() {
        let t = ParamDef(id: "t", name: "T", kind: .toggle, max: 1, cc: 1)
        #expect(t.midiValue(for: 0) == 0)
        #expect(t.midiValue(for: 1) == 127)
        #expect(t.midiValue(for: 0.49) == 0)
        #expect(t.midiValue(for: 0.5) == 127)
        #expect(t.display(1) == "On" && t.display(0) == "Off")
    }

    @Test("display text includes unit and decimals")
    func display() {
        #expect(def("retuneSpeed").display(20) == "20 ms")
        #expect(def("naturalVibrato").display(-1.25) == "-1.2 dB" || def("naturalVibrato").display(-1.25) == "-1.3 dB")
        #expect(def("humanize").display(30) == "30")      // no unit → no trailing space
        #expect(def("key").display(9) == "A")
    }

    @Test("default CCs, in the order of Auto-Tune's MIDI Control Assignments; 13 (Target Notes Via MIDI) stays free")
    func defaultCCs() {
        let ordered = ParamDef.inPluginOrder(ParamDef.autoTuneDefaults)
        #expect(ordered.mappable.map(\.cc) == [1, 3, 5, 7, 9, 11, 2, 4, 6, 8, 10, 12, 14, 15])
        #expect(ordered.other.isEmpty)
    }

    @Test("defaults: unique ids, valid CCs, defaults inside their ranges")
    func defaultsSane() {
        let all = ParamDef.autoTuneDefaults
        #expect(Set(all.map(\.id)).count == all.count)
        for d in all {
            #expect((0...127).contains(d.cc), "\(d.id) CC out of range")
            #expect((1...16).contains(d.channel))
            #expect(d.clamp(d.defaultValue) == d.defaultValue, "\(d.id) default outside its range")
        }
        let enabledCCs = all.filter(\.enabled).map(\.cc)
        #expect(Set(enabledCCs).count == enabledCCs.count, "two enabled parameters share a CC")
    }
}

@Suite("Presets, setlist names, input limits")
struct PresetTests {
    @Test("name and notes are capped at their limits")
    func clamps() {
        #expect(Preset.clampName(String(repeating: "x", count: 500)).count == Preset.maxNameLength)
        #expect(Preset.clampName("Natural") == "Natural")
        #expect(Preset.clampNotes(String(repeating: "n", count: 2000)).count == Preset.maxNotesLength)
        #expect(Preset.clampNotes("é🎤 notes") == "é🎤 notes")
    }

    @Test("fromDefaults fills every parameter with its default")
    func fromDefaults() {
        let p = Preset.fromDefaults("X", params: ParamDef.autoTuneDefaults)
        #expect(p.values.count == ParamDef.autoTuneDefaults.count)
        #expect(p.values["retuneSpeed"] == def("retuneSpeed").defaultValue)
        #expect(p.programChange == nil && p.notes.isEmpty)
    }

    @Test("key name shown in SHOW mode combines Key and Scale")
    func keyName() {
        var p = Preset.fromDefaults("X", params: ParamDef.autoTuneDefaults)
        p.values["key"] = 9; p.values["scale"] = 1
        #expect(p.keyName(ParamDef.autoTuneDefaults) == "A Minor")
        p.values["key"] = nil   // missing value → parameter default (C)
        #expect(p.keyName(ParamDef.autoTuneDefaults) == "C Minor")
        #expect(p.keyName(ParamDef.autoTuneDefaults.filter { $0.id != "scale" }) == "C")
        #expect(p.keyName([]) == "—")
    }

    @Test("setlist names are made safe for file names", arguments: [
        ("  ../a/b:c  ", "-a-b-c"),
        ("LUNA", "LUNA"),
        ("...hidden", "hidden"),
        ("line\nbreak", "linebreak"),
    ])
    func sanitizeName(raw: String, expected: String) {
        #expect(SetlistFile.sanitizeName(raw) == expected)
    }

    @Test("blank or dots-only setlist names are rejected", arguments: ["", "   ", "...", "\n"])
    func sanitizeRejects(raw: String) {
        #expect(SetlistFile.sanitizeName(raw) == nil)
    }

    @Test("long setlist names are capped")
    func sanitizeLength() {
        #expect(SetlistFile.sanitizeName(String(repeating: "a", count: 100))?.count == SetlistFile.maxNameLength)
    }

    @Test("number fields accept ASCII digits only, up to the field's length")
    func intFieldSanitize() {
        #expect(IntField.sanitize("12a3", maxDigits: 3) == "123")
        #expect(IntField.sanitize("1278", maxDigits: 3) == "127")
        #expect(IntField.sanitize("-5 ٣.2", maxDigits: 3) == "52")
        #expect(IntField.sanitize("123", maxDigits: 2) == "12")
    }
}

@Suite("Saved files stay readable")
struct PersistenceFormatTests {
    @Test("config round-trips through JSON")
    func configRoundTrip() throws {
        var c = AppConfig()
        c.mode = .show
        c.showModeMonitorShown = true
        c.remoteBehaviors = [RemoteAction.openAutoTune.rawValue: .toggle]
        c.mappings[RemoteAction.next.rawValue] = MIDITrigger(kind: .cc, channel: 2, number: 64)
        let back = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(c))
        #expect(back.mode == .show)
        #expect(back.showModeMonitorShown == true)
        #expect(back.remoteBehaviors?[RemoteAction.openAutoTune.rawValue] == .toggle)
        #expect(back.mappings[RemoteAction.next.rawValue] == MIDITrigger(kind: .cc, channel: 2, number: 64))
    }

    @Test("a config written before the optional settings existed still loads")
    func olderConfigDecodes() throws {
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AppConfig())) as! [String: Any]
        for key in ["bypassTargets", "monitorHidden", "showModeMonitorShown", "mode", "currentSetlist",
                    "remoteBehaviors", "remoteDisabledSources", "outputUniqueID", "outputName"] {
            obj[key] = nil
        }
        let c = try JSONDecoder().decode(AppConfig.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(c.mode == nil && c.showModeMonitorShown == nil)
        #expect(c.params.count == ParamDef.autoTuneDefaults.count)
    }

    @Test("a setlist file round-trips, including dates")
    func setlistRoundTrip() throws {
        let p = Preset.fromDefaults("Song", params: ParamDef.autoTuneDefaults)
        let file = SetlistFile(name: "LUNA", presets: [p], selectedID: p.id, savedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let back = try dec.decode(SetlistFile.self, from: enc.encode(file))
        #expect(back.presets == [p] && back.selectedID == p.id && back.savedAt == file.savedAt)
    }

    @Test("remote action ids are stable (they are stored in config.json)")
    func remoteActionIDs() {
        #expect(RemoteAction.allCases.map(\.rawValue) == ["previous", "next", "resend", "first", "toggleBypass", "openAutoTune"])
    }
}

@Suite("Scale migration and plug-in order")
struct ScaleMigrationAndOrderTests {
    private func legacyParams() -> [ParamDef] {
        var params = ParamDef.autoTuneDefaults
        let i = params.firstIndex { $0.id == "scale" }!
        params[i] = ParamDef(id: "scale", name: "Scale", kind: .discrete, defaultValue: 1,
                             options: ParamDef.legacyScaleOptions, cc: 5, channel: 3, enabled: false)
        return params
    }

    @Test("the 1.1 Key and Scale definitions are upgraded, keeping CC, channel and on/off")
    func migratesDefinition() {
        var params = legacyParams()
        let k = params.firstIndex { $0.id == "key" }!
        params[k].optionValues = nil; params[k].cc = 2
        #expect(ParamDef.migrateParamDefs(&params))
        let s = params.first { $0.id == "scale" }!
        #expect(s.options == ["Major", "Minor", "Chromatic"] && s.optionValues == [0, 5, 10])
        #expect(s.cc == 5 && s.channel == 3 && !s.enabled)
        let key = params.first { $0.id == "key" }!
        #expect(key.optionValues == ParamDef.keyValues && key.cc == 2)
        #expect(!ParamDef.migrateParamDefs(&params))   // already current → no change
    }

    @Test("the interim Major/Minor = 0/1 Scale is upgraded too")
    func migratesInterimScale() {
        var params = ParamDef.autoTuneDefaults
        let i = params.firstIndex { $0.id == "scale" }!
        params[i].options = ["Major", "Minor"]; params[i].optionValues = [0, 1]; params[i].cc = 3
        #expect(ParamDef.migrateParamDefs(&params))
        #expect(params[i].optionValues == [0, 5, 10] && params[i].cc == 3)
    }

    @Test("parameters Auto-Tune can't map over MIDI are removed from saved settings; the rest keep their CCs")
    func removesUnmappable() {
        var params = ParamDef.autoTuneDefaults
        params.insert(ParamDef(id: "inputType", name: "Input Type", kind: .discrete, options: ["A", "B"], cc: 20), at: 0)
        params.append(ParamDef(id: "classicMode", name: "Classic Mode", kind: .toggle, max: 1, cc: 27))
        params.append(ParamDef(id: "tracking", name: "Tracking", kind: .continuous, max: 100, cc: 29))
        params[params.firstIndex { $0.id == "retuneSpeed" }!].cc = 1
        #expect(ParamDef.migrateParamDefs(&params))
        #expect(params.map(\.id) == ParamDef.autoTuneDefaults.map(\.id))
        #expect(params.first { $0.id == "retuneSpeed" }?.cc == 1)
        #expect(ParamDef.autoTuneDefaults.allSatisfy { !ParamDef.removedIDs.contains($0.id) })
    }

    @Test("hand-edited Key / Scale definitions are left alone")
    func customScaleUntouched() {
        var params = legacyParams()
        let i = params.firstIndex { $0.id == "scale" }!
        params[i].optionValues = [3, 0, 1]
        let k = params.firstIndex { $0.id == "key" }!
        params[k].optionValues = Array(0..<12)
        let before = params
        #expect(!ParamDef.migrateParamDefs(&params))
        #expect(params == before)
    }

    @Test("1.1 preset values: Chromatic, Major, Minor keep their meaning; current files untouched")
    func upgradesValues() {
        let scale = ParamDef.autoTuneDefaults.first { $0.id == "scale" }
        let old = [0.0, 1, 2].map { Preset(name: "", values: ["scale": $0]) } + [Preset(name: "no scale")]
        let up = PresetFormat.upgrade(old, from: nil, scale: scale)
        #expect(up.map { $0.values["scale"] } == [2, 0, 1, nil])
        #expect(PresetFormat.upgrade(old, from: PresetFormat.current, scale: scale) == old)
        // A custom Scale menu means we can't know what the old indices meant → leave them.
        var custom = scale!; custom.options = ["A", "B", "C"]
        #expect(PresetFormat.upgrade(old, from: nil, scale: custom) == old)
    }

    @Test("CC Map order follows Auto-Tune's MIDI Control Assignments; unmappable ones come last")
    func pluginOrder() {
        let (mappable, other) = ParamDef.inPluginOrder(ParamDef.autoTuneDefaults)
        #expect(mappable.map(\.name) == ["Retune Speed", "Key", "Scale", "Flex-Tune", "Humanize", "Natural Vibrato",
                                         "Vibrato Shape", "Vibrato Rate", "Variation", "Onset Delay", "Onset Rate",
                                         "Pitch Amount", "Amplitude Amount", "Formant Amount"])
        #expect(other.isEmpty && mappable.count == ParamDef.autoTuneDefaults.count)
    }
}

@Suite("Version label in the window title")
struct AppInfoTests {
    @Test("version plus build date and time; version alone when the date is unknown")
    func label() {
        let d = Date(timeIntervalSince1970: 1_794_855_000)
        let s = AppInfo.versionLabel(buildDate: d, version: "1.1")
        #expect(s.hasPrefix("1.1 (") && s.hasSuffix(")") && s.count > 10)
        #expect(AppInfo.versionLabel(buildDate: nil, version: "1.1") == "1.1")
        #expect(AppInfo.withLabel("1.3", "BETA") == "1.3 BETA")
        #expect(AppInfo.withLabel("1.3", nil) == "1.3" && AppInfo.withLabel("1.3", " ") == "1.3")
    }
}

@Suite("Library merge and setlist names")
struct LibraryMergeTests {
    @Test("identical copies are stored once; a changed copy is kept as its own preset")
    func merge() {
        let a = Preset(name: "A"), b = Preset(name: "B")
        var lib = [a]
        var a2 = a; a2.notes = "changed"
        let ids = LibraryMerge.merge([a, b, a2], into: &lib)
        #expect(lib.count == 3 && lib[1] == b && lib[2].notes == "changed" && lib[2].id != a.id)
        #expect(ids == [a.id, b.id, lib[2].id])
    }

    @Test("a preset listed twice in one old setlist is listed once")
    func mergeDuplicates() {
        let a = Preset(name: "A")
        var lib: [Preset] = []
        #expect(LibraryMerge.merge([a, a], into: &lib) == [a.id] && lib.count == 1)
    }

    @Test("unique names add a number, ignore capitals, and stay within the length limit")
    func uniqueName() {
        #expect(SetlistFile.uniqueName("LUNA", taken: []) == "LUNA")
        #expect(SetlistFile.uniqueName("LUNA", taken: ["luna", "LUNA 2"]) == "LUNA 3")
        let long = String(repeating: "x", count: SetlistFile.maxNameLength)
        let n = SetlistFile.uniqueName(long, taken: [long])
        #expect(n.count == SetlistFile.maxNameLength && n.hasSuffix(" 2"))
    }
}
