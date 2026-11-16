import Foundation
import Testing
@testable import ATPresets

/// One scratch data folder for the whole run, set before AppModel.dir is first read.
/// ATPRESETS_OFFLINE keeps the model away from CoreMIDI and UAD Console: nothing is ever sent.
private let scratchDir: URL = {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ATPresetsTests-\(UUID().uuidString)")
    setenv("ATPRESETS_DATA_DIR", dir.path, 1)
    setenv("ATPRESETS_OFFLINE", "1", 1)
    return dir
}()

@MainActor
private func freshModel(config: String? = nil) throws -> AppModel {
    let dir = scratchDir
    // Hard stop if storage isn't redirected — never touch the user's real presets.
    try #require(AppModel.dir.standardizedFileURL.path == dir.standardizedFileURL.path, "data folder not redirected: \(AppModel.dir.path)")
    try? FileManager.default.removeItem(at: dir)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    if let config { try Data(config.utf8).write(to: dir.appendingPathComponent("config.json")) }
    return AppModel()
}

/// A second model reading what the first one saved (like relaunching the app).
@MainActor
private func relaunch(_ m: AppModel) -> AppModel {
    m.saveNow()
    return AppModel()
}

@Suite("App model (offline, scratch data folder)", .serialized)
@MainActor
struct AppModelTests {
    // MARK: Startup

    @Test("first launch: two example presets, first one selected, PRESET mode")
    func firstLaunch() throws {
        let m = try freshModel()
        #expect(m.presets.map(\.name) == ["Natural", "Hard Tune"])
        #expect(m.selectedPreset?.name == "Natural")
        #expect(m.mode == .preset && !m.isLive)
    }

    @Test("always starts in PRESET mode, even if it was quit in SHOW mode")
    func startsInPresetMode() throws {
        let m = try freshModel()
        m.setMode(.show)
        #expect(m.isLive)
        #expect(relaunch(m).mode == .preset)
    }

    @Test("presets and selection survive a relaunch; over-long names from disk are trimmed")
    func persistence() throws {
        let m = try freshModel()
        m.addPreset()
        m.updateSelected { $0.name = "Third"; $0.notes = "n" }
        let id = m.selectedPreset!.id
        let again = relaunch(m)
        #expect(again.presets.count == 3 && again.selectedPreset?.id == id && again.selectedPreset?.notes == "n")

        // Write an over-long name straight into presets.json.
        var lib = PresetLibrary(presets: again.presets, selectedID: id)
        lib.presets[0].name = String(repeating: "x", count: 200)
        try JSONEncoder().encode(lib).write(to: AppModel.dir.appendingPathComponent("presets.json"))
        #expect(AppModel().presets[0].name.count == Preset.maxNameLength)
    }

    @Test("upgrading from 1.1: Scale definition and saved Scale values are converted once")
    func scaleUpgradeOnLaunch() throws {
        var config = AppConfig()
        config.params = ParamDef.autoTuneDefaults
        let i = config.params.firstIndex { $0.id == "scale" }!
        config.params[i] = ParamDef(id: "scale", name: "Scale", kind: .discrete, defaultValue: 1,
                                    options: ParamDef.legacyScaleOptions, cc: 22)
        _ = try freshModel(config: String(decoding: try JSONEncoder().encode(config), as: UTF8.self))   // writes the 1.1 config
        // A 1.1 presets.json: no "format" key, Major = 1, Minor = 2.
        let minor = Preset(name: "Minor song", values: ["scale": 2]), major = Preset(name: "Major song", values: ["scale": 1])
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(PresetLibrary(presets: [minor, major], selectedID: nil))) as! [String: Any]
        json["format"] = nil
        try JSONSerialization.data(withJSONObject: json).write(to: AppModel.dir.appendingPathComponent("presets.json"))

        let m = AppModel()
        #expect(m.config.params.first { $0.id == "scale" }?.options == ["Major", "Minor", "Chromatic"])
        #expect(m.presets.map { $0.keyName(m.config.params) } == ["C Minor", "C Major"])
        #expect(m.presets.map { $0.values["scale"] } == [1, 0])
        // Saved in the new format → converting again on the next launch must not flip anything.
        let again = relaunch(m)
        #expect(again.presets.map { $0.values["scale"] } == [1, 0])
    }

    @Test("a broken config.json falls back to defaults instead of crashing")
    func brokenConfig() throws {
        let m = try freshModel(config: "{ not json")
        #expect(m.config.params.count == ParamDef.autoTuneDefaults.count)
    }

    // MARK: Navigation & editing

    @Test("next / previous stop at the ends; first jumps to the top")
    func navigation() throws {
        let m = try freshModel()
        m.addPreset()                                   // 3 presets, the new one (index 1) selected
        #expect(m.selectedIndex == 1)
        m.next(); m.next(); m.next()
        #expect(m.selectedIndex == 2)
        m.previous(); m.previous(); m.previous()
        #expect(m.selectedIndex == 0)
        m.next(); m.first()
        #expect(m.selectedIndex == 0)
    }

    @Test("navigation on an empty list does nothing")
    func emptyNavigation() throws {
        let m = try freshModel()
        m.newSetlist()
        m.next(); m.previous(); m.first(); m.deleteSelected(); m.duplicatePreset(); m.sendCurrent()
        #expect(m.presets.isEmpty && m.selectedPreset == nil)
    }

    @Test("add inserts after the selection; duplicate copies values with ' copy' (name still capped)")
    func addAndDuplicate() throws {
        let m = try freshModel()
        m.addPreset()
        #expect(m.presets.map(\.name) == ["Natural", "Preset 3", "Hard Tune"])
        m.first()
        m.updateSelected { $0.name = String(repeating: "L", count: Preset.maxNameLength) }
        m.duplicatePreset()
        let copy = m.selectedPreset!
        #expect(m.selectedIndex == 1)
        #expect(copy.name.hasSuffix(" copy") && copy.name.count <= Preset.maxNameLength)
        #expect(copy.values == m.presets[0].values && copy.id != m.presets[0].id)
    }

    @Test("delete selects the neighbour; deleting the last preset leaves nothing selected")
    func delete() throws {
        let m = try freshModel()
        m.next()                                  // Hard Tune (last)
        m.deleteSelected()
        #expect(m.presets.map(\.name) == ["Natural"] && m.selectedPreset?.name == "Natural")
        m.deleteSelected()
        #expect(m.presets.isEmpty && m.selectedPreset == nil)
    }

    @Test("reordering keeps the selection on the same preset")
    func move() throws {
        let m = try freshModel()
        let natural = m.selectedPreset!.id
        m.movePresets(from: IndexSet(integer: 0), to: 2)
        #expect(m.presets.map(\.name) == ["Hard Tune", "Natural"])
        #expect(m.selectedPreset?.id == natural && m.selectedIndex == 1)
    }

    @Test("parameter values are clamped to the parameter's range")
    func setValueClamps() throws {
        let m = try freshModel()
        let retune = m.config.params.first { $0.id == "retuneSpeed" }!
        m.setValue(retune, 9999)
        #expect(m.value(retune) == retune.max)
        m.setValue(retune, -5)
        #expect(m.value(retune) == retune.min)
    }

    @Test("one MIDI channel for all parameters, clamped to 1…16; reset keeps the channel")
    func paramChannel() throws {
        let m = try freshModel()
        m.setParamChannel(20)
        #expect(m.paramChannel == 16 && m.config.params.allSatisfy { $0.channel == 16 })
        m.updateParam("retuneSpeed") { $0.cc = 99 }
        m.resetParamMap()
        #expect(m.config.params.first { $0.id == "retuneSpeed" }?.cc == 23)
        #expect(m.paramChannel == 16)
    }

    // MARK: Modes & sending (offline: no output, so nothing can reach a real bus)

    @Test("with no output, sending is dropped and logged rather than sent")
    func noOutputDrops() throws {
        let m = try freshModel()
        #expect(m.output == nil)
        m.sendCurrent()
        #expect(m.log.contains { $0.text.hasPrefix("No output — dropped") })
    }

    @Test("SHOW mode recalls the preset when switching; PRESET mode never does")
    func recallOnlyInShowMode() throws {
        let m = try freshModel()
        m.next()
        #expect(!m.log.contains { $0.text.contains("Recall") })
        m.setMode(.show)
        m.previous()
        #expect(m.log.contains { $0.text.contains("Recall “Natural”") })
    }

    @Test("MIDI Monitor visibility is remembered separately per mode")
    func monitorPerMode() throws {
        let m = try freshModel()
        #expect(m.showMonitor == true)              // PRESET: shown by default
        m.setMode(.show)
        #expect(m.showMonitor == false)             // SHOW: collapsed by default
        m.showMonitor = true
        m.setMode(.preset)
        m.showMonitor = false
        m.setMode(.show)
        #expect(m.showMonitor == true)
        m.setMode(.preset)
        #expect(m.showMonitor == false)
    }

    @Test("remote buttons default to Momentary; the choice is saved")
    func remoteBehavior() throws {
        let m = try freshModel()
        #expect(RemoteAction.allCases.allSatisfy { m.behavior(for: $0) == .momentary })
        m.setBehavior(.toggle, for: .openAutoTune)
        #expect(relaunch(m).behavior(for: .openAutoTune) == .toggle)
    }

    // MARK: UAD Console unavailable

    @Test("without UAD Console: bypass and the Auto-Tune window report why, and the message clears itself later")
    func consoleUnavailable() throws {
        let m = try freshModel()
        #expect(m.bypassStatus == .unavailable)
        #expect(m.consoleUnavailableReason == "UAD Console not reachable")
        m.toggleBypass()
        #expect(m.log.last?.text == "Bypass: UAD Console not reachable")
        m.setAutoTuneWindow(nil)
        #expect(m.autoTuneWindowProblem == .unavailable("UAD Console not reachable"))
        #expect(m.autoTuneWindowTargets.isEmpty)
        m.clearResolvedAutoTuneWindowProblem()      // still unreachable → message stays
        #expect(m.autoTuneWindowProblem != nil)
    }

    // MARK: Setlists

    @Test("setlists: save, switch, dirty tracking, revert, clear, delete")
    func setlists() throws {
        let m = try freshModel()
        m.newSetlist()
        #expect(m.presets.isEmpty && !m.setlistDirty && m.currentSetlist == nil && m.setlistTitle == "Untitled setlist")
        m.addPreset(); m.addPreset()
        m.updateSelected { $0.name = "Luna hard" }
        #expect(m.setlistDirty)
        #expect(m.saveSetlist(as: "LUNA") && !m.setlistDirty && m.currentSetlist == "LUNA")

        m.newSetlist(); m.addPreset()
        m.updateSelected { $0.name = "Jasper soft" }
        #expect(m.saveSetlist(as: "JASPER"))
        #expect(m.savedSetlists == ["JASPER", "LUNA"])

        #expect(m.openSetlist("LUNA") && m.presets.count == 2 && m.selectedPreset?.name == "Luna hard")
        #expect(!m.setlistDirty)
        m.select(m.presets[0].id)
        #expect(!m.setlistDirty, "changing the selection is not an edit")
        m.updateSelected { $0.notes = "changed" }
        #expect(m.setlistDirty)
        #expect(m.openSetlist("LUNA") && !m.presets.contains { $0.notes == "changed" }, "re-open = revert")

        m.clearSetlist()
        #expect(m.presets.isEmpty && m.setlistDirty && m.currentSetlist == "LUNA")
        #expect(m.openSetlist("LUNA") && m.presets.count == 2, "clear without saving leaves the file alone")

        m.deleteSavedSetlist("JASPER")
        #expect(m.savedSetlists == ["LUNA"])
        #expect(!m.openSetlist("JASPER") && m.currentSetlist == "LUNA", "opening a deleted setlist fails safely")
    }

    @Test("the current setlist and its saved state survive a relaunch")
    func setlistRelaunch() throws {
        let m = try freshModel()
        #expect(m.saveSetlist(as: "SHOW"))
        let again = relaunch(m)
        #expect(again.currentSetlist == "SHOW" && !again.setlistDirty)
    }

    @Test("a setlist name that's empty after cleaning is refused")
    func badSetlistName() throws {
        let m = try freshModel()
        #expect(!m.saveSetlist(as: "  ...  "))
        #expect(m.savedSetlists.isEmpty)
    }

    @Test("a selection id that isn't in the opened file falls back to the first preset")
    func setlistStaleSelection() throws {
        let m = try freshModel()
        #expect(m.saveSetlist(as: "S"))
        let url = AppModel.setlistsDir.appendingPathComponent("S.json")
        var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        obj["selectedID"] = UUID().uuidString
        try JSONSerialization.data(withJSONObject: obj).write(to: url)
        #expect(m.openSetlist("S") && m.selectedIndex == 0)
    }

    // MARK: Song-list import

    private func songFile(_ text: String, name: String = "Luna Show.txt") throws -> URL {
        let url = scratchDir.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test("import adds presets with name, Key and Scale; nothing changes before confirming")
    func importAdds() async throws {
        let m = try freshModel()
        await m.beginImport(try songFile("Halo - Am\nRoyals - D\nSkyfall - Cm"))
        #expect(m.presets.count == 2, "reading alone must not add anything")
        let review = try #require(m.importReview)
        #expect(review.songs.count == 3 && review.replace == false && review.usedOCR == false)

        #expect(m.applyImport() == 3)
        #expect(m.importReview == nil)
        #expect(m.presets.map(\.name) == ["Natural", "Hard Tune", "Halo", "Royals", "Skyfall"])
        let halo = m.presets[2]
        #expect(halo.keyName(m.config.params) == "A Minor")
        #expect(m.presets[3].keyName(m.config.params) == "D Major")
        #expect(m.presets[4].keyName(m.config.params) == "C Minor")
        #expect(m.selectedPreset?.name == "Halo")
        #expect(halo.values["retuneSpeed"] == m.config.params.first { $0.id == "retuneSpeed" }!.defaultValue)
        #expect(m.setlistDirty)
    }

    @Test("unticked lines and edits in the review are respected")
    func importEdits() async throws {
        let m = try freshModel()
        await m.beginImport(try songFile("Halo - Am\nRoyals - D"))
        m.importReview!.songs[0].include = false
        m.importReview!.songs[1].name = "Royals (Lorde)"
        m.importReview!.songs[1].key = SongKey(pitchClass: 10, minor: true)
        m.applyImport()
        #expect(m.presets.last?.name == "Royals (Lorde)")
        #expect(m.presets.last?.keyName(m.config.params) == "Bb Minor")
        #expect(m.presets.count == 3)
    }

    @Test("import as a new setlist: replaces the list, untitled, Save As offers the file name")
    func importNewSetlist() async throws {
        let m = try freshModel()
        #expect(m.saveSetlist(as: "OLD"))
        await m.beginImport(try songFile("Halo - Am\nRoyals - D"))
        m.importReview!.replace = true
        m.applyImport()
        #expect(m.presets.map(\.name) == ["Halo", "Royals"])
        #expect(m.currentSetlist == nil && m.suggestedSetlistName == "Luna Show")
        #expect(m.openSetlist("OLD") && m.presets.count == 2 && m.presets[0].name == "Natural", "saved setlist untouched")
    }

    @Test("songs already in the setlist start unticked, so importing twice doesn't double them")
    func importDuplicates() async throws {
        let m = try freshModel()
        await m.beginImport(try songFile("Halo - Am\nNATURAL - D\nRoyals - D"))
        #expect(m.importReview!.songs.map(\.include) == [true, false, true])   // "Natural" exists already
        m.applyImport()
        await m.beginImport(try songFile("Halo - Am\nRoyals - D\nSkyfall - Cm"))
        #expect(m.importReview!.songs.filter(\.include).map(\.name) == ["Skyfall"])
    }

    @Test("an empty list starts as a new setlist by default")
    func importIntoEmpty() async throws {
        let m = try freshModel()
        m.newSetlist()
        await m.beginImport(try songFile("Halo - Am"))
        #expect(m.importReview?.replace == true)
    }

    @Test("'other settings from' copies the template's values but not its notes or Program Change")
    func importTemplate() async throws {
        let m = try freshModel()
        m.updateSelected { $0.values["retuneSpeed"] = 0; $0.notes = "template notes"; $0.programChange = 5 }
        let template = m.selectedPreset!
        await m.beginImport(try songFile("Halo - Am\nRoyals"))
        m.importReview!.templateID = template.id
        m.importReview!.songs[1].include = true
        m.applyImport()
        let halo = m.presets.first { $0.name == "Halo" }!, royals = m.presets.first { $0.name == "Royals" }!
        #expect(halo.values["retuneSpeed"] == 0 && halo.notes.isEmpty && halo.programChange == nil)
        #expect(halo.keyName(m.config.params) == "A Minor")
        #expect(royals.values["key"] == template.values["key"], "no key in the file → template's key stays")
        #expect(halo.id != template.id)
    }

    @Test("importing in SHOW mode never recalls (sends) a preset")
    func importInShowMode() async throws {
        let m = try freshModel()
        m.setMode(.show)
        await m.beginImport(try songFile("Halo - Am"))
        m.applyImport()
        #expect(m.selectedPreset?.name == "Halo")
        #expect(!m.log.contains { $0.text.contains("Recall") })
    }

    @Test("files without songs or of the wrong type report an error and open no review")
    func importErrors() async throws {
        let m = try freshModel()
        await m.beginImport(try songFile("123\n---", name: "numbers.txt"))
        #expect(m.importReview == nil && m.importError != nil)
        m.importError = nil
        let zip = scratchDir.appendingPathComponent("x.zip")
        try Data([0x50, 0x4B, 0x03, 0x04]).write(to: zip)
        await m.beginImport(zip)
        #expect(m.importReview == nil && m.importError?.contains("isn't a file type") == true)
    }

    @Test("key option lookup works with sharps, flats and a custom Key menu")
    func keyOptionLookup() throws {
        let keyDef = ParamDef.autoTuneDefaults.first { $0.id == "key" }!
        #expect(AppModel.keyOptionIndex(1, in: keyDef) == 1)    // C# option for C#/Db
        #expect(AppModel.keyOptionIndex(3, in: keyDef) == 3)    // Eb option for D#/Eb
        var custom = keyDef
        custom.options = ["C", "Db", "D", "D#"]
        #expect(AppModel.keyOptionIndex(1, in: custom) == 1 && AppModel.keyOptionIndex(3, in: custom) == 3)
        #expect(AppModel.keyOptionIndex(7, in: custom) == nil)
        let scale = ParamDef.autoTuneDefaults.first { $0.id == "scale" }!
        #expect(AppModel.scaleOptionIndex(minor: true, in: scale) == 1 && AppModel.scaleOptionIndex(minor: false, in: scale) == 0)
    }
}
