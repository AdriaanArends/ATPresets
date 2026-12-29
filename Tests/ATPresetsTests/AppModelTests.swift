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

/// A model on a data folder with two presets, "Natural" and "Hard Tune", both in the current
/// setlist "My Setlist" (Natural selected) — the starting point most tests build on.
/// `empty: true` = a brand-new install (nothing on disk). With `config`, only that file is written.
@MainActor
private func freshModel(config: String? = nil, empty: Bool = false) throws -> AppModel {
    let dir = scratchDir
    // Hard stop if storage isn't redirected — never touch the user's real presets.
    try #require(AppModel.dir.standardizedFileURL.path == dir.standardizedFileURL.path, "data folder not redirected: \(AppModel.dir.path)")
    try? FileManager.default.removeItem(at: dir)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    if let config {
        try Data(config.utf8).write(to: dir.appendingPathComponent("config.json"))
    } else if !empty {
        try writeStarterData(dir)
    }
    return AppModel()
}

private func writeStarterData(_ dir: URL) throws {
    let params = ParamDef.autoTuneDefaults
    var natural = Preset.fromDefaults("Natural", params: params)
    natural.values["retuneSpeed"] = 40; natural.values["humanize"] = 30; natural.values["flexTune"] = 20
    natural.notes = "Transparent correction for ballads."
    var hard = Preset.fromDefaults("Hard Tune", params: params)
    hard.values["retuneSpeed"] = 0; hard.values["humanize"] = 0; hard.values["flexTune"] = 0
    hard.notes = "Classic robotic effect."
    try JSONEncoder().encode(PresetLibrary(presets: [natural, hard])).write(to: dir.appendingPathComponent("presets.json"))
    var config = AppConfig(); config.currentSetlist = "My Setlist"
    try JSONEncoder().encode(config).write(to: dir.appendingPathComponent("config.json"))
    let setlists = dir.appendingPathComponent("Setlists")
    try FileManager.default.createDirectory(at: setlists, withIntermediateDirectories: true)
    let file = SetlistFile(name: "My Setlist", presetIDs: [natural.id, hard.id], selectedID: natural.id)
    try JSONEncoder().encode(file).write(to: setlists.appendingPathComponent("My Setlist.json"))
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

    @Test("first launch on a new Mac: no presets, no setlist, PRESET mode, nothing to warn about")
    func firstLaunch() throws {
        let m = try freshModel(empty: true)
        #expect(m.library.isEmpty && m.presets.isEmpty && m.selectedPreset == nil)
        #expect(m.currentSetlist == nil && m.savedSetlists.isEmpty)
        #expect(m.mode == .preset && !m.isLive)
        #expect(m.startupWarning == nil)
        let again = relaunch(m)
        #expect(again.library.isEmpty && again.savedSetlists.isEmpty && again.startupWarning == nil)
        #expect(!FileManager.default.fileExists(atPath: AppModel.setlistsDir.path), "no setlist files")
    }

    @Test("starting empty: a new setlist, then typing a song name in Add Presets creates the first preset")
    func firstSteps() throws {
        let m = try freshModel(empty: true)
        m.next(); m.previous(); m.sendCurrent(); m.deleteSelected()       // nothing to do, no crash
        #expect(m.createSetlist("First Show") == "First Show")
        m.openPicker()
        m.picker?.search = "Halo"; m.pickerSubmit()
        #expect(m.presets.map(\.name) == ["Halo"] && m.library.count == 1)
        #expect(m.selectedPreset?.name == "Halo")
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

    @Test("a broken config.json falls back to defaults, keeps a copy of the file and shows a warning")
    func brokenConfig() throws {
        let m = try freshModel(config: "{ not json")
        #expect(m.config.params.count == ParamDef.autoTuneDefaults.count)
        #expect(m.startupWarning?.contains("config.json) could not be read") == true)
        #expect(m.startupWarning?.contains("presets.json") == false, "the presets are fine")
        m.saveNow()                                              // replaces config.json with the defaults…
        #expect(try backedUpFile("config.json") == "{ not json", "…but the damaged file is kept")
        #expect(AppModel().startupWarning == nil, "only warned once")
    }

    @Test("config.json and presets.json both broken: one backup with both, one warning naming both")
    func brokenConfigAndPresets() throws {
        _ = try freshModel()
        for f in ["config.json", "presets.json"] { try Data("{ \(f)".utf8).write(to: AppModel.dir.appendingPathComponent(f)) }
        let m = AppModel()
        #expect(m.startupWarning?.contains("config.json") == true && m.startupWarning?.contains("presets.json") == true)
        #expect(try backedUpFile("config.json") == "{ config.json")
        #expect(try backedUpFile("presets.json") == "{ presets.json")
    }

    @Test("a broken config.json that can't be backed up is not overwritten")
    func brokenConfigNoBackup() throws {
        _ = try freshModel(empty: true)
        let url = AppModel.dir.appendingPathComponent("config.json")
        try Data("{ not json".utf8).write(to: url)
        try Data().write(to: AppModel.dir.appendingPathComponent("Backups"))   // a file in the way: no backup possible
        let m = AppModel()
        #expect(m.startupWarning?.contains("could not be copied") == true)
        m.addPreset()
        m.saveNow()
        #expect(try String(contentsOf: url, encoding: .utf8) == "{ not json")
        #expect(AppModel().library.count == 1, "presets are still saved")
    }

    /// The text of a file in the (only) "Before recovery" backup.
    private func backedUpFile(_ name: String) throws -> String {
        let dir = AppModel.dir.appendingPathComponent("Backups")
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("Before recovery") }
        try #require(backups.count == 1)
        return try String(contentsOf: dir.appendingPathComponent("\(backups[0])/\(name)"), encoding: .utf8)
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
        m.createSetlist("Empty")
        m.next(); m.previous(); m.first(); m.deleteSelected(); m.duplicatePreset(); m.sendCurrent()
        #expect(m.presets.isEmpty && m.selectedPreset == nil && m.library.count == 2)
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
        #expect(m.config.params.first { $0.id == "retuneSpeed" }?.cc == 1)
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

    /// Stands in for the MIDI output: records what is sent, and can be made to fail.
    private final class FakeOutput { var sent: [MIDIMsg] = []; var status: OSStatus = noErr }
    private func connect(_ m: AppModel) -> FakeOutput {
        let out = FakeOutput()
        m.testOutput = { out.sent.append($0); return out.status }
        return out
    }

    @Test("entering SHOW mode sends nothing but says the song isn't sent; First sends it, once")
    func notSentAfterEnteringShow() throws {
        let m = try freshModel()
        let out = connect(m)
        #expect(!m.currentSongNotSent, "PRESET mode never warns")
        m.setMode(.show)
        #expect(out.sent.isEmpty && m.currentSongNotSent)
        m.first()                                                // already the first song
        #expect(!m.currentSongNotSent)
        #expect(out.sent.count == m.config.params.filter(\.enabled).count)
        let n = out.sent.count
        m.first(); m.previous()
        #expect(out.sent.count == n, "already sent: not sent again")
    }

    @Test("switching songs in SHOW mode sends them, so there's no warning; Next on an unsent last song sends it")
    func notSentAndNext() throws {
        let m = try freshModel()
        let out = connect(m)
        m.setMode(.show)
        m.next()
        #expect(!out.sent.isEmpty && !m.currentSongNotSent)
        m.setMode(.preset)
        m.updateSelected { $0.values["retuneSpeed"] = 200 }      // edited after it was sent
        m.setMode(.show)
        #expect(m.currentSongNotSent)
        out.sent = []
        m.next()                                                 // stays on the last song
        #expect(m.selectedPreset?.name == "Hard Tune" && !out.sent.isEmpty && !m.currentSongNotSent)
    }

    @Test("a song tested in PRESET mode counts as sent; the Program Change counts too")
    func testedSongIsSent() throws {
        let m = try freshModel()
        _ = connect(m)
        m.updateSelected { $0.programChange = 5 }
        m.sendCurrent()
        m.setMode(.show)
        #expect(!m.currentSongNotSent)
        m.setMode(.preset)
        m.updateSelected { $0.programChange = 6 }
        m.setMode(.show)
        #expect(m.currentSongNotSent)
    }

    @Test("opening another setlist in SHOW mode sends nothing but says the song isn't sent")
    func notSentAfterOpeningSetlist() throws {
        let m = try freshModel()
        m.createSetlist("Other", with: [m.presets[1].id])
        m.openSetlist("My Setlist")
        let out = connect(m)
        m.setMode(.show)
        m.first()
        out.sent = []
        m.openSetlist("Other")
        #expect(out.sent.isEmpty && m.currentSongNotSent)
        m.sendCurrent()
    }

    @Test("a raw test CC that changes one of the song's values makes it unsent; an unrelated CC doesn't")
    func rawSendChangesSong() throws {
        let m = try freshModel()
        _ = connect(m)
        m.setMode(.show)
        m.first()
        m.sendRaw(cc: 119, value: 1, channel: 1)
        #expect(!m.currentSongNotSent)
        m.sendRaw(cc: 1, value: 99, channel: 1)                 // Retune Speed
        #expect(m.currentSongNotSent)
    }

    @Test("a failed send leaves the song marked as not sent")
    func failedSendIsNotSent() throws {
        let m = try freshModel()
        let out = connect(m)
        out.status = -1
        m.setMode(.show)
        m.next()
        #expect(!out.sent.isEmpty && m.currentSongNotSent)
    }

    @Test("without an output: SHOW mode says why, by name when the chosen bus is offline, and songs stay unsent")
    func outputProblem() throws {
        let m = try freshModel()
        #expect(m.outputProblem == "No MIDI output is chosen")
        m.config.outputName = "IAC Driver UAD"
        #expect(m.outputProblem == "“IAC Driver UAD” is offline")
        m.setMode(.show)
        m.next()
        #expect(m.currentSongNotSent, "dropped, not sent")
        _ = connect(m)
        #expect(m.outputProblem == nil && m.currentSongNotSent, "back online: still has to be sent")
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

    // MARK: All Presets & setlists

    @Test("starter data: the presets are in All Presets and in “My Setlist”")
    func starterSetlist() throws {
        let m = try freshModel()
        #expect(m.library.map(\.name) == ["Natural", "Hard Tune"])
        #expect(m.currentSetlist == "My Setlist" && m.savedSetlists == ["My Setlist"])
        #expect(m.setlistTitle == "My Setlist" && m.selectedPreset?.name == "Natural")
    }

    @Test("a preset is stored once: editing it shows in every setlist that has it")
    func sharedPresets() throws {
        let m = try freshModel()
        let natural = m.library[0].id
        m.createSetlist("LUNA", with: [natural])
        m.updateSelected { $0.notes = "edited in LUNA" }
        m.openSetlist("My Setlist")
        #expect(m.presets.first { $0.id == natural }?.notes == "edited in LUNA")
        #expect(m.setlists(containing: natural) == ["LUNA", "My Setlist"])
        #expect(m.library.count == 2)
    }

    @Test("adding: after the current song, in order, never twice; the setlist is saved straight away")
    func addToSetlist() throws {
        let m = try freshModel()
        m.sidebarTab = .library
        m.addPreset(); m.addPreset()                         // two presets only in All Presets
        let a = m.library[2].id, b = m.library[3].id
        #expect(m.presets.count == 2 && !m.isInCurrentSetlist(a))
        m.sidebarTab = .setlist
        m.first()
        #expect(m.addToSetlist([a, b, a], after: m.selectedID) == [a, b])
        #expect(m.presets.map(\.id) == [m.library[0].id, a, b, m.library[1].id])
        #expect(m.addToSetlist([a], after: nil).isEmpty, "already in the setlist")
        #expect(m.selectedPreset?.name == "Natural", "adding never changes the current song")
        #expect(relaunch(m).presets.map(\.id) == [m.library[0].id, a, b, m.library[1].id])
    }

    @Test("All Presets tab: + and duplicate don't touch the setlist; the editor edits the library selection")
    func libraryTab() throws {
        let m = try freshModel()
        m.sidebarTab = .library
        m.addPreset()
        let new = try #require(m.libraryID)
        #expect(m.presets.count == 2 && m.library.count == 3)
        #expect(m.editingPreset?.id == new && m.selectedPreset?.name == "Natural")
        m.updateSelected { $0.name = "Library only" }
        #expect(m.preset(new)?.name == "Library only" && m.selectedPreset?.name == "Natural")
        m.duplicatePreset()
        #expect(m.editingPreset?.name == "Library only copy" && m.presets.count == 2)
    }

    @Test("Setlist tab: − removes the song only; All Presets: delete removes it from every setlist")
    func removeVersusDelete() throws {
        let m = try freshModel()
        let natural = m.library[0].id
        m.createSetlist("LUNA", with: [natural])
        m.openSetlist("My Setlist")
        m.deleteSelected()                                   // removes Natural from My Setlist
        #expect(m.presets.map(\.name) == ["Hard Tune"] && m.preset(natural) != nil)
        #expect(m.selectedPreset?.name == "Hard Tune")
        m.sidebarTab = .library
        m.selectInLibrary(natural)
        m.deleteSelected()                                   // deletes Natural everywhere
        #expect(m.preset(natural) == nil && m.setlists(containing: natural).isEmpty)
        let again = relaunch(m)
        #expect(again.library.count == 1)
        #expect(again.openSetlist("LUNA") && again.presets.isEmpty)
    }

    @Test("setlists: create, switch (current song remembered), rename, duplicate, remove all, delete")
    func setlistManagement() throws {
        let m = try freshModel()
        let (natural, hard) = (m.library[0].id, m.library[1].id)
        m.next()                                             // My Setlist: on Hard Tune
        #expect(m.createSetlist("LUNA", with: [hard, natural]) == "LUNA")
        #expect(m.selectedID == hard, "a new setlist starts on its first song")
        #expect(m.createSetlist("luna") == nil && m.createSetlist("  ..  ") == nil, "taken or empty names are refused")
        #expect(m.openSetlist("My Setlist") && m.selectedID == hard, "back where we were")

        #expect(m.renameSetlist("LUNA", to: "LUNA Tour") && m.savedSetlists == ["LUNA Tour", "My Setlist"])
        #expect(!m.renameSetlist("LUNA Tour", to: "my setlist"), "can't take another setlist's name")
        #expect(m.duplicateSetlist("LUNA Tour", as: "LUNA Encore") && m.currentSetlist == "LUNA Encore")
        #expect(m.presets.map(\.id) == [hard, natural])
        m.clearSetlist()
        #expect(m.presets.isEmpty && m.library.count == 2)
        m.deleteSetlist("LUNA Encore")
        #expect(m.currentSetlist == nil && m.presets.isEmpty && m.selectedPreset == nil)
        #expect(!m.openSetlist("LUNA Encore"))

        let again = relaunch(m)
        #expect(again.savedSetlists == ["LUNA Tour", "My Setlist"] && again.currentSetlist == nil)
        let files = try FileManager.default.contentsOfDirectory(atPath: AppModel.setlistsDir.path).sorted()
        #expect(files == ["LUNA Tour.json", "My Setlist.json"])
    }

    @Test("SHOW mode: adding songs never recalls or changes the current song")
    func addInShowMode() throws {
        let m = try freshModel()
        m.sidebarTab = .library
        m.addPreset()
        let new = try #require(m.libraryID)
        m.setMode(.show)
        m.openPicker()
        m.pickerAdd(new)
        #expect(m.isInCurrentSetlist(new) && m.selectedPreset?.name == "Natural")
        #expect(!m.log.contains { $0.text.contains("Recall") })
    }

    @Test("search finds names and keys, ignoring case and accents")
    func search() throws {
        let m = try freshModel()
        m.updateSelected { $0.name = "Café del Mar"; $0.values["key"] = 9; $0.values["scale"] = 1 }   // A Minor
        #expect(m.librarySorted(matching: "cafe").map(\.name) == ["Café del Mar"])
        #expect(m.librarySorted(matching: "Am").map(\.name) == ["Café del Mar"])
        #expect(m.librarySorted(matching: "a minor").count == 1)
        #expect(m.librarySorted().map(\.name) == ["Café del Mar", "Hard Tune"])
        #expect(m.librarySorted(matching: "o").isEmpty, "a letter of “Minor” is not a key search")
        #expect(m.librarySorted(matching: "A").map(\.name) == ["Café del Mar", "Hard Tune"], "names containing “a”")
    }

    // MARK: Review fixes (1.3 beta)

    /// A data folder with a setlist file in the current format whose presets are in presets.json.
    private func setlistOnDisk() throws -> (setlist: URL, contents: Data) {
        let m = try freshModel()
        m.createSetlist("LUNA", with: m.library.map(\.id))
        m.saveNow()
        let url = AppModel.setlistsDir.appendingPathComponent("LUNA.json")
        return (url, try Data(contentsOf: url))
    }

    @Test("a damaged presets.json: setlists are left alone, a backup is made and a warning shown")
    func damagedLibrary() throws {
        let (url, before) = try setlistOnDisk()
        try Data("{ broken".utf8).write(to: AppModel.dir.appendingPathComponent("presets.json"))
        let m = AppModel()
        #expect(m.startupWarning?.contains("could not be read") == true)
        #expect(m.openSetlist("LUNA") && m.presets.isEmpty)
        m.select(nil); m.next()                                  // navigating doesn't rewrite it
        m.saveNow()
        #expect(try Data(contentsOf: url) == before, "the setlist file is unchanged")
        let backups = try FileManager.default.contentsOfDirectory(atPath: AppModel.dir.appendingPathComponent("Backups").path)
        let recovery = try #require(backups.first { $0.hasPrefix("Before recovery") })
        let saved = AppModel.dir.appendingPathComponent("Backups/\(recovery)/presets.json")
        #expect(try String(contentsOf: saved, encoding: .utf8) == "{ broken", "the damaged file is kept")
    }

    @Test("presets.json missing while setlists list presets: same protection")
    func missingLibrary() throws {
        let (url, before) = try setlistOnDisk()
        try FileManager.default.removeItem(at: AppModel.dir.appendingPathComponent("presets.json"))
        let m = AppModel()
        #expect(m.startupWarning?.contains("is missing") == true)
        m.saveNow()
        #expect(try Data(contentsOf: url) == before)
    }

    @Test("a normal first launch shows no warning and makes no backup")
    func noWarningNormally() throws {
        let m = try freshModel()
        #expect(m.startupWarning == nil)
        #expect(!FileManager.default.fileExists(atPath: AppModel.dir.appendingPathComponent("Backups").path))
        #expect(relaunch(m).startupWarning == nil)
    }

    @Test("SHOW mode: the current song can't be removed; another song can, without recalling anything")
    func showModeRemove() throws {
        let m = try freshModel()
        m.setMode(.show)
        let current = try #require(m.selectedID)
        m.removeFromSetlist(current)
        #expect(m.isInCurrentSetlist(current) && m.selectedID == current)
        m.removeFromSetlist(m.presets[1].id)
        #expect(m.presets.count == 1 && m.selectedID == current)
        #expect(!m.log.contains { $0.text.contains("Recall") })
    }

    @Test("SHOW mode: New Preset and Duplicate do nothing (they'd put a preset in the show and send it)")
    func showModeNewDuplicate() throws {
        let m = try freshModel()
        m.setMode(.show)
        m.addPreset(); m.duplicatePreset()
        #expect(m.library.count == 2 && m.presets.count == 2 && m.selectedPreset?.name == "Natural")
        #expect(!m.log.contains { $0.text.contains("Recall") })
    }

    @Test("a setlist file that can't be read keeps its name: never overwritten by new, rename or import")
    func unreadableSetlistName() async throws {
        let m0 = try freshModel()
        m0.saveNow()
        let broken = AppModel.setlistsDir.appendingPathComponent("Tour.json")
        try Data("not json".utf8).write(to: broken)
        let m = AppModel()
        #expect(m.unreadableSetlists == ["Tour"] && !m.savedSetlists.contains("Tour"))
        #expect(m.createSetlist("Tour") == nil && m.createSetlist("tour") == nil)
        #expect(!m.renameSetlist("My Setlist", to: "Tour"))
        await m.beginImport(try songFile("Halo - Am", name: "Tour.txt"))
        m.importReview!.target = .newSetlist
        m.applyImport()
        #expect(m.currentSetlist == "Tour 2")
        m.saveNow()
        #expect(try String(contentsOf: broken, encoding: .utf8) == "not json")
    }

    @Test("deleting the last preset (alphabetically) selects the new last one, not the first")
    func deleteLastSelectsPrevious() throws {
        let m = try freshModel()
        m.sidebarTab = .library
        m.addPreset(); m.updateSelected { $0.name = "Zulu" }
        m.deleteSelected()
        #expect(m.editingPreset?.name == "Natural")            // Hard Tune, Natural → last is Natural
        m.selectInLibrary(m.librarySorted().first?.id)
        m.deleteSelected()                                   // Hard Tune → the one after it
        #expect(m.editingPreset?.name == "Natural")
    }

    @Test("import reports only the songs that went in")
    func importCountsPlaced() async throws {
        let m = try freshModel()
        await m.beginImport(try songFile("Natural\nHalo - Am\nHalo - Am"))
        for i in m.importReview!.songs.indices { m.importReview!.songs[i].include = true }
        #expect(m.applyImport() == 1, "Natural is already there, Halo is listed twice")
        #expect(m.presets.map(\.name) == ["Natural", "Hard Tune", "Halo"])
        #expect(m.log.last?.text.contains("2 skipped") == true)
    }

    // MARK: Add Presets sheet

    @Test("picker: Return adds the first match after the current song and keeps the picking order")
    func pickerFlow() throws {
        let m = try freshModel()
        m.sidebarTab = .library
        for name in ["Halo", "Royals", "Skyfall"] { m.addPreset(); m.updateSelected { $0.name = name } }
        m.sidebarTab = .setlist
        m.first()                                            // Natural
        m.openPicker()
        m.picker?.search = "sky"; m.pickerSubmit()
        m.picker?.search = "hal"; m.pickerSubmit()
        #expect(m.presets.map(\.name) == ["Natural", "Skyfall", "Halo", "Hard Tune"])
        #expect(m.picker?.search == "" && m.picker?.added == 2)
        m.picker?.search = "o"                               // matches Halo (already added) and Royals
        m.pickerMoveHighlight(1)                             // ↓ skips songs already in the setlist
        let highlighted = try #require(m.picker?.highlighted)
        #expect(m.preset(highlighted)?.name == "Royals")
        m.pickerSubmit()
        #expect(m.isInCurrentSetlist(highlighted))
        #expect(m.selectedPreset?.name == "Natural")
    }

    @Test("picker: no match → Return creates a preset with that name and adds it")
    func pickerCreates() throws {
        let m = try freshModel()
        m.openPicker()
        m.picker?.search = "  Brand New Song "
        m.pickerSubmit()
        #expect(m.presets.map(\.name) == ["Natural", "Brand New Song", "Hard Tune"], "after the current song")
        #expect(m.library.contains { $0.name == "Brand New Song" })
        m.picker?.search = "Natural"                          // only match is already in the setlist
        m.pickerSubmit()
        #expect(m.presets.count == 3, "nothing added twice")
    }

    @Test("picker needs a setlist")
    func pickerWithoutSetlist() throws {
        let m = try freshModel()
        m.deleteSetlist("My Setlist")
        m.openPicker()
        #expect(m.picker == nil)
    }

    // MARK: Upgrading from 1.2 (setlist files held their own copies)

    private func write1_2Data(current: String?, working: [Preset], setlists: [String: [Preset]]) throws {
        let dir = scratchDir
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Setlists"), withIntermediateDirectories: true)
        var config = AppConfig(); config.currentSetlist = current
        try JSONEncoder().encode(config).write(to: dir.appendingPathComponent("config.json"))
        var lib = try JSONSerialization.jsonObject(with: JSONEncoder().encode(PresetLibrary(presets: working, selectedID: working.last?.id))) as! [String: Any]
        lib["format"] = 2
        try JSONSerialization.data(withJSONObject: lib).write(to: dir.appendingPathComponent("presets.json"))
        for (name, ps) in setlists {
            let file: [String: Any] = ["name": name, "format": 2, "selectedID": ps.first!.id.uuidString,
                                       "presets": try JSONSerialization.jsonObject(with: JSONEncoder().encode(ps))]
            try JSONSerialization.data(withJSONObject: file).write(to: dir.appendingPathComponent("Setlists/\(name).json"))
        }
    }

    @Test("1.2 data: every preset ends up in All Presets once; setlists keep their songs; a backup is made")
    func upgradeFrom1_2() throws {
        let halo = Preset(name: "Halo", values: ["key": 9]), royals = Preset(name: "Royals"), sky = Preset(name: "Skyfall")
        var haloEdited = halo; haloEdited.values["retuneSpeed"] = 0          // LUNA's copy was changed
        try write1_2Data(current: "JASPER", working: [halo, royals],
                         setlists: ["JASPER": [halo, royals], "LUNA": [haloEdited, sky]])
        let m = AppModel()
        #expect(m.currentSetlist == "JASPER")
        #expect(m.presets.map(\.id) == [halo.id, royals.id])
        #expect(m.selectedID == royals.id, "the old selection is kept")
        #expect(m.library.count == 4, "Halo twice (two different versions), Royals, Skyfall")
        #expect(m.openSetlist("LUNA"))
        #expect(m.presets.map(\.name) == ["Halo", "Skyfall"] && m.presets[0].values["retuneSpeed"] == 0)
        #expect(m.presets[0].id != halo.id)
        let backups = try FileManager.default.contentsOfDirectory(atPath: AppModel.dir.appendingPathComponent("Backups").path)
        #expect(backups.count == 1 && backups[0].hasPrefix("Before All Presets upgrade"))

        // Upgraded once: the next launch reads the new format as it is.
        let again = relaunch(m)
        #expect(again.library.count == 4 && again.savedSetlists == ["JASPER", "LUNA"])
        let file = try JSONSerialization.jsonObject(with: Data(contentsOf: AppModel.setlistsDir.appendingPathComponent("LUNA.json"))) as! [String: Any]
        #expect(file["presets"] == nil && (file["presetIDs"] as? [String])?.count == 2 && file["format"] as? Int == 3)
        #expect(try FileManager.default.contentsOfDirectory(atPath: AppModel.dir.appendingPathComponent("Backups").path).count == 1)
    }

    @Test("1.2 data with unsaved changes: both the saved setlist and the unsaved version are kept")
    func upgradeUnsaved() throws {
        let a = Preset(name: "A"), b = Preset(name: "B"), c = Preset(name: "C")
        try write1_2Data(current: "SHOW", working: [a, b, c], setlists: ["SHOW": [a, b]])
        let m = AppModel()
        #expect(m.currentSetlist == "SHOW (unsaved changes)" && m.presets.map(\.name) == ["A", "B", "C"])
        #expect(m.openSetlist("SHOW") && m.presets.map(\.name) == ["A", "B"])
        #expect(m.library.count == 3)
    }

    @Test("1.2 data with an untitled list: it becomes “My Setlist”")
    func upgradeUntitled() throws {
        let a = Preset(name: "Pant")
        try write1_2Data(current: nil, working: [a], setlists: [:])
        let m = AppModel()
        #expect(m.currentSetlist == "My Setlist" && m.presets.map(\.id) == [a.id])
    }

    @Test("a setlist listing a preset that no longer exists drops it instead of failing")
    func danglingIDs() throws {
        let m = try freshModel()
        m.saveNow()
        let url = AppModel.setlistsDir.appendingPathComponent("My Setlist.json")
        var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        obj["presetIDs"] = (obj["presetIDs"] as! [String]) + [UUID().uuidString]
        obj["selectedID"] = UUID().uuidString
        try JSONSerialization.data(withJSONObject: obj).write(to: url)
        let again = AppModel()
        #expect(again.presets.count == 2 && again.selectedIndex == 0)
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
        #expect(review.songs.count == 3 && review.target == .currentSetlist && review.usedOCR == false)

        #expect(m.applyImport() == 3)
        #expect(m.importReview == nil)
        #expect(m.presets.map(\.name) == ["Natural", "Hard Tune", "Halo", "Royals", "Skyfall"])
        let halo = m.presets[2]
        #expect(halo.keyName(m.config.params) == "A Minor")
        #expect(m.presets[3].keyName(m.config.params) == "D Major")
        #expect(m.presets[4].keyName(m.config.params) == "C Minor")
        #expect(m.selectedPreset?.name == "Halo")
        #expect(halo.values["retuneSpeed"] == m.config.params.first { $0.id == "retuneSpeed" }!.defaultValue)
        #expect(m.library.count == 5)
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

    @Test("import as a new setlist: named after the file, becomes current; the old one is untouched")
    func importNewSetlist() async throws {
        let m = try freshModel()
        await m.beginImport(try songFile("Halo - Am\nRoyals - D"))
        m.importReview!.target = .newSetlist
        m.applyImport()
        #expect(m.currentSetlist == "Luna Show" && m.presets.map(\.name) == ["Halo", "Royals"])
        #expect(m.openSetlist("My Setlist") && m.presets.map(\.name) == ["Natural", "Hard Tune"])
        await m.beginImport(try songFile("Skyfall"))
        m.importReview!.target = .newSetlist
        m.applyImport()
        #expect(m.currentSetlist == "Luna Show 2", "a taken name gets a number")
    }

    @Test("import into All Presets only: no setlist changes")
    func importLibraryOnly() async throws {
        let m = try freshModel()
        await m.beginImport(try songFile("Halo - Am"))
        m.importReview!.target = .libraryOnly
        m.applyImport()
        #expect(m.presets.count == 2 && m.library.map(\.name).contains("Halo"))
        #expect(m.sidebarTab == .library && m.editingPreset?.name == "Halo")
    }

    @Test("import reuses a preset with the same name and key; another key makes a new one")
    func importReuses() async throws {
        let m = try freshModel()
        m.sidebarTab = .library
        m.addPreset()
        m.updateSelected { $0.name = "Halo"; $0.values["key"] = 9; $0.values["scale"] = 1; $0.values["retuneSpeed"] = 7 }
        let halo = m.editingPreset!
        await m.beginImport(try songFile("halo - Am\nHalo - D"))
        let songs = m.importReview!.songs
        #expect(m.existingPreset(for: songs[0])?.id == halo.id)
        #expect(m.existingPreset(for: songs[1]) == nil && m.sameNameOtherPreset(songs[1])?.id == halo.id)
        m.importReview!.target = .newSetlist
        m.applyImport()
        #expect(m.presets.count == 2 && m.presets[0].id == halo.id && m.presets[0].values["retuneSpeed"] == 7)
        #expect(m.presets[1].id != halo.id && m.presets[1].keyName(m.config.params) == "D Major")
        #expect(m.library.filter { $0.name == "Halo" }.count == 2)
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

    @Test("an empty setlist (or none) imports as a new setlist by default")
    func importIntoEmpty() async throws {
        let m = try freshModel()
        m.createSetlist("Empty")
        await m.beginImport(try songFile("Halo - Am"))
        #expect(m.importReview?.target == .newSetlist)
        m.cancelImport()
        m.deleteSetlist("Empty")
        await m.beginImport(try songFile("Halo - Am"))
        m.importReview!.target = .currentSetlist         // no current setlist → a new one is made
        m.applyImport()
        #expect(m.currentSetlist == "Luna Show" && m.presets.map(\.name) == ["Halo"])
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

    @Test("importing in SHOW mode never recalls (sends) a preset or changes the current song")
    func importInShowMode() async throws {
        let m = try freshModel()
        m.setMode(.show)
        await m.beginImport(try songFile("Halo - Am"))
        m.applyImport()
        #expect(m.presets.last?.name == "Halo")
        #expect(m.selectedPreset?.name == "Natural")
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

    // MARK: Artists

    /// Library: Halo + Royals (LUNA), Halo + Zon (JASPER), Natural + Hard Tune (no artist).
    private func artistModel() throws -> AppModel {
        let m = try freshModel()
        m.sidebarTab = .library
        for (name, artist) in [("Halo", "LUNA"), ("Royals", "LUNA"), ("Halo", "JASPER"), ("Zon", "JASPER")] {
            m.addPreset()
            m.updateSelected { $0.name = name }
            m.setArtist(artist, for: [m.libraryID!])
        }
        return m
    }
    private func id(_ m: AppModel, _ name: String, _ artist: String) -> UUID {
        m.library.first { $0.name == name && $0.artist == artist }!.id
    }

    @Test("presets saved before artists existed load without one; an artist survives a relaunch")
    func artistPersistence() throws {
        let m = try freshModel()
        m.saveNow()
        let url = AppModel.dir.appendingPathComponent("presets.json")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        json["presets"] = (json["presets"] as! [[String: Any]]).map { p in var p = p; p["artist"] = nil; return p }
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let old = AppModel()
        #expect(old.startupWarning == nil && old.library.count == 2 && old.library.allSatisfy { $0.artist.isEmpty })
        old.setArtist("LUNA", for: [old.library[0].id])
        #expect(relaunch(old).library.map(\.artist) == ["LUNA", ""])
    }

    @Test("All Presets is grouped per artist, those without one last; the filter and search narrow it")
    func artistSectionsAndFilter() throws {
        let m = try artistModel()
        #expect(m.artists == ["JASPER", "LUNA"])
        #expect(m.librarySections.map(\.artist) == ["JASPER", "LUNA", ""])
        #expect(m.librarySections.map { $0.presets.map(\.name) } == [["Halo", "Zon"], ["Halo", "Royals"], ["Hard Tune", "Natural"]])
        m.filterLibrary(.artist("LUNA"))
        #expect(m.librarySections.map { $0.presets.map(\.name) } == [["Halo", "Royals"]])
        #expect(m.libraryID == id(m, "Halo", "LUNA"), "the selection was hidden: first one shown")
        m.filterLibrary(.unassigned)
        #expect(m.librarySections.flatMap(\.presets).map(\.name) == ["Hard Tune", "Natural"])
        m.filterLibrary(.all)
        m.librarySearch = "jas"
        #expect(m.librarySections.map(\.artist) == ["JASPER"], "search finds artists too")
        #expect(m.librarySorted(matching: "ja").isEmpty, "…from 3 letters, so a key search stays a key search")
    }

    @Test("setting the artist of several presets; an existing artist keeps its spelling; blank removes it")
    func setArtistForSeveral() throws {
        let m = try artistModel()
        let ids: Set<UUID> = [id(m, "Natural", ""), id(m, "Hard Tune", "")]
        m.selectInLibrary(ids)
        #expect(m.libraryIDs == ids && m.libraryID == nil && m.editingPreset == nil)
        #expect(m.setArtist("  luna ", for: ids) == "LUNA")
        #expect(m.artists == ["JASPER", "LUNA"] && m.library.filter { $0.artist == "LUNA" }.count == 4)
        m.setArtist("", for: ids)
        #expect(m.library.filter(\.artist.isEmpty).count == 2)
        m.setArtist("Jasper", for: Set(m.library.filter { $0.artist == "JASPER" }.map(\.id)))
        #expect(m.artists == ["Jasper", "LUNA"], "all of an artist's presets: the new spelling is used")
    }

    @Test("renaming an artist changes all its presets and the filter; into an existing name joins them")
    func renameArtist() throws {
        let m = try artistModel()
        m.filterLibrary(.artist("LUNA"))
        m.renameArtist("LUNA", to: "Luna B")
        #expect(m.artists == ["JASPER", "Luna B"] && m.libraryArtist == .artist("Luna B"))
        m.renameArtist("Luna B", to: "jasper")
        #expect(m.artists == ["JASPER"] && m.libraryArtist == .artist("JASPER") && m.library.count == 6)
        m.renameArtist("JASPER", to: "  ")
        #expect(m.artists == ["JASPER"], "a blank name does nothing")
    }

    @Test("new presets get the artist of the filter or of the setlist")
    func newPresetArtist() throws {
        let m = try artistModel()
        m.filterLibrary(.artist("JASPER"))
        m.addPreset()
        #expect(m.editingPreset?.artist == "JASPER")
        m.createSetlist("Show", with: [id(m, "Halo", "LUNA")])
        #expect(m.setlistArtist == "LUNA")
        m.addPreset()
        #expect(m.selectedPreset?.artist == "LUNA")
        m.addToSetlist([id(m, "Zon", "JASPER")], after: nil)
        #expect(m.setlistArtist == nil && m.setlistIsMixed)
        m.createSetlist("luna")
        #expect(m.setlistArtist == "LUNA", "an empty setlist named after an artist is theirs")
    }

    @Test("Add Presets shows the setlist's artist first, says how many are hidden, and creates for that artist")
    func pickerArtist() throws {
        let m = try artistModel()
        m.createSetlist("LUNA")
        m.openPicker()
        #expect(m.picker?.artist == .artist("LUNA"))
        m.picker?.search = "halo"
        #expect(m.pickerMatches.map(\.artist) == ["LUNA"] && m.pickerHiddenMatches == 1)
        m.pickerSubmit()
        m.picker?.search = "Zon"
        m.pickerSubmit()                                          // JASPER's Zon isn't LUNA's
        #expect(m.presets.map(\.name) == ["Halo", "Zon"] && m.presets.allSatisfy { $0.artist == "LUNA" })
    }

    @Test("deleting several presets: gone everywhere, and the one that took their place is selected")
    func deleteSeveral() throws {
        let m = try artistModel()
        m.createSetlist("Mix", with: m.library.map(\.id))
        m.sidebarTab = .library
        m.selectInLibrary([id(m, "Zon", "JASPER"), id(m, "Halo", "LUNA")])
        m.deleteSelected()
        #expect(m.library.count == 4 && m.presets.count == 4)
        #expect(m.libraryID == id(m, "Royals", "LUNA"))
        m.filterLibrary(.artist("LUNA"))
        m.deleteSelected()
        #expect(m.libraryArtist == .all && m.libraryID != nil, "last LUNA preset gone: the filter clears")
    }

    @Test("song-list import: the artist goes on new presets, and another artist's song isn't reused")
    func importArtist() async throws {
        let m = try artistModel()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Festival luna 2026.txt")
        try Data("Halo - C\nZon - C\n".utf8).write(to: url)
        m.createSetlist("Festival", with: [id(m, "Halo", "JASPER")])
        await m.beginImport(url)
        #expect(m.importReview?.artist == "LUNA", "an artist you have, named in the file name")
        #expect(m.importReview?.songs.map(\.include) == [true, true], "the Halo in the setlist is JASPER's")
        m.updateImport(artist: "jasper")
        #expect(m.importReview?.artist == "JASPER" && m.importReview?.songs.map(\.include) == [false, true])
        m.updateImport(artist: "LUNA")
        #expect(m.importReview?.songs.map(\.include) == [true, true])
        m.applyImport()
        #expect(m.presets.map { "\($0.name) \($0.artist)" } == ["Halo JASPER", "Halo LUNA", "Zon LUNA"])
        #expect(m.library.count == 7, "LUNA's Halo is reused, only a Zon for LUNA is new")
    }

    // MARK: Export files

    private var exportURL: URL { FileManager.default.temporaryDirectory.appendingPathComponent("ATPresetsTests export.atpresets") }

    @Test("export everything, import on a new Mac: same presets, artists and setlists; a second time adds nothing")
    func exportEverything() async throws {
        let m = try artistModel()
        m.createSetlist("LUNA Show", with: [id(m, "Royals", "LUNA"), id(m, "Halo", "LUNA")])
        try m.export(.everything, to: exportURL)
        let library = m.library, setlists = m.setlistOrder

        let new = try freshModel(empty: true)
        await new.beginImport(exportURL)
        #expect(new.importError == nil && new.pendingImport == nil && new.importReview == nil)
        #expect(Set(new.library) == Set(library) && new.setlistOrder == setlists)
        #expect(new.currentSetlist != nil && new.selectedPreset != nil)
        #expect(new.importSummary == "Added 6 presets and 2 setlists.")
        await new.beginImport(exportURL)
        #expect(new.library.count == 6 && new.setlistOrder == setlists && new.importSummary?.hasPrefix("Nothing new") == true)
        #expect(relaunch(new).setlistOrder == setlists, "saved")
    }

    @Test("exporting a setlist takes only its songs, in order; exporting an artist takes no setlists")
    func exportScopes() throws {
        let m = try artistModel()
        let ids = [id(m, "Royals", "LUNA"), id(m, "Halo", "LUNA")]
        m.createSetlist("LUNA Show", with: ids)
        let one = m.exportFile(.setlist("LUNA Show"))
        #expect(one.presets.map(\.id) == ids && one.setlists == [.init(name: "LUNA Show", presetIDs: ids)])
        let some = m.exportFile(.presets(Set(ids)))
        #expect(Set(some.presets.map(\.id)) == Set(ids) && some.setlists.isEmpty)
    }

    @Test("a preset that was changed since: asked first; Keep Both keeps yours, once; Replace takes the file's after a backup")
    func importConflict() async throws {
        let m = try freshModel()
        try m.export(.everything, to: exportURL)
        let natural = m.library[0].id
        m.updateSelected { $0.notes = "changed here" }
        await m.beginImport(exportURL)
        var pending = try #require(m.pendingImport)
        #expect(pending.presetConflicts == 1 && m.library.count == 2 && m.importSummary == nil, "nothing happens before the choice")

        m.finishImport(pending, .keepBoth)
        #expect(m.library.count == 3 && m.preset(natural)?.notes == "changed here")
        #expect(m.savedSetlists == ["My Setlist", "My Setlist 2"], "yours, and the file's with its own version")
        await m.beginImport(exportURL)
        #expect(m.pendingImport == nil && m.library.count == 3 && m.savedSetlists.count == 2, "no third copy")

        let again = try freshModel()
        try again.export(.everything, to: exportURL)
        let id = again.library[0].id
        again.updateSelected { $0.notes = "changed here" }
        await again.beginImport(exportURL)
        pending = try #require(again.pendingImport)
        again.finishImport(pending, .replace)
        #expect(again.library.count == 2 && again.preset(id)?.notes == "Transparent correction for ballads.")
        let backups = try FileManager.default.contentsOfDirectory(atPath: AppModel.dir.appendingPathComponent("Backups").path)
        let kept = AppModel.dir.appendingPathComponent("Backups/\(backups.first { $0.hasPrefix("Before import") } ?? "?")/presets.json")
        #expect(try String(contentsOf: kept, encoding: .utf8).contains("changed here"))
    }

    @Test("importing an export in SHOW mode sends nothing and keeps the setlist and song on stage")
    func importExportInShow() async throws {
        let m = try artistModel()
        m.createSetlist("Other", with: [id(m, "Zon", "JASPER")])
        try m.export(.setlist("Other"), to: exportURL)
        let show = try freshModel()
        let out = connect(show)
        show.setMode(.show)
        let song = show.selectedID
        await show.beginImport(exportURL)
        #expect(show.savedSetlists == ["My Setlist", "Other"] && show.library.count == 3)
        #expect(show.currentSetlist == "My Setlist" && show.selectedID == song && out.sent.isEmpty)
    }

    @Test("damaged, foreign and newer files give a clear error and change nothing; wild numbers are limited")
    func badExportFiles() async throws {
        let m = try freshModel()
        for (text, message) in [("{ broken", "isn't an ATPresets export"), ("{\"presets\": []}", "isn't an ATPresets export"),
                                ("{\"app\": \"ATPresets\", \"format\": 99}", "newer version")] {
            try Data(text.utf8).write(to: exportURL)
            await m.beginImport(exportURL)
            #expect(m.importError?.contains(message) == true, "\(text)")
            m.importError = nil
        }
        #expect(m.library.count == 2)
        var wild = Preset(name: "Wild", values: ["key": 1e300]); wild.programChange = 4000
        let file = try PresetExportFile.decode(PresetExportFile(presets: [wild, wild], setlists: [.init(name: "S", presetIDs: [UUID()])]).encoded())
        #expect(file.presets.count == 1 && file.presets[0].programChange == 127)
        _ = file.presets[0].keyName(m.config.params)             // would crash on 1e300
    }
}
