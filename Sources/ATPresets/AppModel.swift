import AppKit
import CoreMIDI
import Foundation
import Observation

enum SidebarTab: String { case setlist, library }

/// State of the "Add Presets" sheet (kept in the model: @State isn't available with the CLT).
struct PresetPicker: Identifiable {
    let id = UUID()
    /// New songs go after this one; it moves to each song added, so they keep the picking order.
    var insertAfter: UUID?
    var search = ""
    var artist: ArtistFilter = .all
    /// Row chosen with ↑ / ↓ (Return adds it).
    var highlighted: UUID?
    var added = 0
}

struct LogLine: Identifiable {
    enum Dir: String { case out = "OUT", inp = "IN ", bus = "BUS", uac = "UAC", sys = "SYS" }
    let id: Int
    let time: String
    let dir: Dir
    let text: String
}

@MainActor
@Observable
final class AppModel {
    /// All Presets: every preset, each stored once (presets.json).
    private(set) var library: [Preset] = [] { didSet { reindexLibrary() } }
    /// Position of each preset in `library`, for fast lookups (kept in step by `library`'s didSet).
    @ObservationIgnored private var libraryIndex: [UUID: Int] = [:]
    /// Every setlist: name → its songs, as ids of library presets (Setlists/<name>.json).
    private(set) var setlistOrder: [String: [UUID]] = [:]
    /// The current song of the current setlist (what SHOW mode, next/previous and the remote use).
    private(set) var selectedID: UUID?
    /// The presets selected in the All Presets tab (several with ⌘-click / ⇧-click).
    private(set) var libraryIDs: Set<UUID> = []
    /// The one selected preset (nil when none or several are).
    private(set) var libraryID: UUID? {
        get { libraryIDs.count == 1 ? libraryIDs.first : nil }
        set { libraryIDs = newValue.map { [$0] } ?? [] }
    }
    /// The artist filter of the All Presets tab.
    private(set) var libraryArtist: ArtistFilter = .all
    /// Which list the sidebar shows in PRESET mode (SHOW mode always shows the setlist).
    var sidebarTab: SidebarTab = .setlist
    var librarySearch = ""
    /// The "Add Presets" sheet (nil = closed).
    var picker: PresetPicker?
    var config = AppConfig()

    private(set) var destinations: [MIDIEndpointInfo] = []
    private(set) var sources: [MIDIEndpointInfo] = []
    private(set) var log: [LogLine] = []
    var monitorPaused = false
    var learning: RemoteAction?
    var followLog = true
    var showDisabledParams = false
    var setupTab: SetupTab = .connections
    var testCC = 20
    var testValue = 64
    var testChannel = 1
    private(set) var midiError: String?

    enum BypassStatus { case unavailable, active, bypassed, mixed }
    private(set) var consoleState: UAConsoleClient.State = .offline
    private(set) var autoTunes: [UAConsoleClient.Instance] = []
    private(set) var bypassStates: [String: Bool] = [:]   // bypassPath -> on
    @ObservationIgnored private let console = UAConsoleClient()
    @ObservationIgnored private var bypassVerifyWork: DispatchWorkItem?
    @ObservationIgnored private var bypassVerifyGen = 0
    static let bypassMaxRetries = 3

    @ObservationIgnored private let engine = MIDIEngine()
    @ObservationIgnored private var lastSent: [String: UInt8] = [:]
    /// The last value that really went out per MIDI control: what Auto-Tune has now, as far as we know.
    /// Used to tell whether the current song has been sent.
    private var delivered: [MIDIControl: UInt8] = [:]
    /// Test hook: receives messages instead of the MIDI output (tests have no real output).
    @ObservationIgnored var testOutput: ((MIDIMsg) -> OSStatus)?
    @ObservationIgnored private var lastFullSend = Date.distantPast
    @ObservationIgnored private var saveWork: DispatchWorkItem?
    /// Current song per setlist, so switching back returns to where you were.
    @ObservationIgnored private var setlistSelection: [String: UUID] = [:]
    /// Setlists whose file needs writing on the next save.
    @ObservationIgnored private var dirtySetlists: Set<String> = []
    @ObservationIgnored private var logSeq = 0
    @ObservationIgnored private var knownSourceNames: Set<String> = []
    @ObservationIgnored private let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f
    }()

    static let maxLogLines = 1500

    init() {
        load()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        if let out = ProcessInfo.processInfo.environment["ATPRESETS_SNAPSHOT"] { scheduleSnapshot(to: out) }
        // Test hook: ATPRESETS_OFFLINE=1 never touches CoreMIDI or UAD Console (unit tests).
        guard ProcessInfo.processInfo.environment["ATPRESETS_OFFLINE"] == nil else { return }
        // Defer MIDI setup until after the first frame so the window appears instantly.
        DispatchQueue.main.async { [weak self] in
            self?.startMIDI()
            self?.startConsole()
        }
    }

    // MARK: - Derived

    /// The current setlist's songs, in order.
    var presets: [Preset] { setlistIDs.compactMap { preset($0) } }
    var setlistIDs: [UUID] { currentSetlist.flatMap { setlistOrder[$0] } ?? [] }
    var selectedIndex: Int? { selectedID.flatMap { setlistIDs.firstIndex(of: $0) } }
    var selectedPreset: Preset? { selectedIndex == nil ? nil : preset(selectedID) }
    func preset(_ id: UUID?) -> Preset? {
        guard let id, let i = libraryIndex[id], i < library.count, library[i].id == id else { return nil }
        return library[i]
    }

    private func reindexLibrary() {
        libraryIndex = Dictionary(library.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// The preset the editor shows: the All Presets selection on that tab, otherwise the current song.
    var editingID: UUID? { !isLive && sidebarTab == .library ? libraryID : selectedID }
    var editingPreset: Preset? { preset(editingID) }

    func isInCurrentSetlist(_ id: UUID) -> Bool { setlistIDs.contains(id) }
    /// Names of the setlists a preset is in.
    func setlists(containing id: UUID) -> [String] { savedSetlists.filter { setlistOrder[$0]?.contains(id) == true } }

    /// The library, alphabetically, filtered by name or key ("halo", "A minor", "Am").
    func librarySorted(matching query: String = "", artist: ArtistFilter = .all) -> [Preset] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let params = config.params
        return library
            .filter { artist.includes($0) && (q.isEmpty || Self.matches($0, q, params)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Name contains the query, or the query names the preset's key: "Am", "C#m", "Bb", "A minor",
    /// "a min" (a key is matched from its start, so "o" doesn't match every "Minor").
    static func matches(_ p: Preset, _ query: String, _ params: [ParamDef]) -> Bool {
        let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if p.name.range(of: query, options: opts) != nil { return true }
        // An artist from the start of a word, 3+ letters: "Am" should find a key, not everything by Amira.
        if query.count >= 3, (" " + p.artist).range(of: " " + query, options: opts) != nil { return true }
        let key = p.keyName(params)                                 // "A Minor"
        guard key != "—", let first = query.uppercased().first, "ABCDEFG".contains(first) else { return false }
        if query.count >= 3, key.range(of: query, options: opts.union(.anchored)) != nil { return true }
        return p.shortKeyName(params).compare(query, options: opts) == .orderedSame
    }

    // MARK: Artists

    /// Every artist that has presets, alphabetically.
    var artists: [String] { Self.artists(in: library) }

    private static func artists(in presets: [Preset]) -> [String] {
        var seen = Set<String>()
        return presets.map(\.artist).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// What All Presets lists: per artist (those without one last), filtered by artist and search text.
    var librarySections: [(artist: String, presets: [Preset])] {
        let shown = librarySorted(matching: librarySearch, artist: libraryArtist)
        return (Self.artists(in: shown) + [""]).map { a in (a, shown.filter { Preset.sameArtist($0.artist, a) }) }
            .filter { !$0.1.isEmpty }
    }
    private var libraryShownIDs: [UUID] { librarySections.flatMap { $0.presets.map(\.id) } }

    /// The selected presets, in the order they're listed.
    var librarySelection: [UUID] {
        let shown = libraryShownIDs.filter(libraryIDs.contains)
        return shown + librarySorted().map(\.id).filter { libraryIDs.contains($0) && !shown.contains($0) }
    }

    /// Filters All Presets. If that hides the selection, the first preset shown is selected.
    func filterLibrary(_ f: ArtistFilter) {
        libraryArtist = f
        let shown = libraryShownIDs
        if libraryIDs.isDisjoint(with: shown) { libraryID = shown.first }
    }

    /// A filter on an artist who has no presets (any more) would show an empty list: back to all.
    private func dropEmptyArtistFilter() {
        if libraryArtist != .all, !library.contains(where: libraryArtist.includes) { libraryArtist = .all }
    }

    /// Whose setlist the current one is: the artist all its songs share, or, while it's empty, the
    /// artist it is named after. nil for a mixed setlist.
    var setlistArtist: String? {
        let songs = presets
        guard let first = songs.first else {
            return currentSetlist.flatMap { name in artists.first { Preset.sameArtist($0, name) } }
        }
        return !first.artist.isEmpty && songs.allSatisfy { Preset.sameArtist($0.artist, first.artist) } ? first.artist : nil
    }
    /// The current setlist has songs of more than one artist (then the lists show whose each song is).
    var setlistIsMixed: Bool { Set(presets.map { $0.artist.lowercased() }).count > 1 }

    /// Sets the artist of presets ("" = none). An artist that exists keeps its spelling: "luna" → "LUNA".
    /// Returns the name used.
    @discardableResult
    func setArtist(_ raw: String, for ids: Set<UUID>) -> String {
        let typed = Preset.cleanArtist(raw)
        let name = Self.artists(in: library.filter { !ids.contains($0.id) }).first { Preset.sameArtist($0, typed) } ?? typed
        var n = 0
        for i in library.indices where ids.contains(library[i].id) && library[i].artist != name {
            library[i].artist = name; n += 1
        }
        guard n > 0 else { return name }
        dropEmptyArtistFilter()
        append(.sys, "\(name.isEmpty ? "Artist removed" : "Artist “\(name)” set") for \(n) preset\(n == 1 ? "" : "s")")
        scheduleSave()
        return name
    }

    /// Renames an artist everywhere (into an existing name = the two become one).
    func renameArtist(_ old: String, to raw: String) {
        guard !old.isEmpty, !Preset.cleanArtist(raw).isEmpty else { return }
        let filtered = libraryArtist.artistName.map { Preset.sameArtist($0, old) } ?? false
        let name = setArtist(raw, for: Set(library.filter { Preset.sameArtist($0.artist, old) }.map(\.id)))
        if filtered { libraryArtist = .artist(name) }
    }

    /// The IAC source that carries our own output back (same bus as the output). Never used as input.
    func isOutputBus(_ s: MIDIEndpointInfo) -> Bool {
        guard s.isIAC, let out = output else { return false }
        return (s.entity != 0 && s.entity == out.entity) || s.name == out.name
    }
    /// Every source that can be used for remote mapping: hardware controllers + other IAC buses.
    var remoteCandidates: [MIDIEndpointInfo] { sources.filter { !isOutputBus($0) } }
    func isRemoteEnabled(_ s: MIDIEndpointInfo) -> Bool { !(config.remoteDisabledSources ?? []).contains(s.name) }
    func setRemoteEnabled(_ s: MIDIEndpointInfo, _ on: Bool) {
        var off = Set(config.remoteDisabledSources ?? [])
        if on { off.remove(s.name) } else { off.insert(s.name) }
        config.remoteDisabledSources = off.sorted()
        append(.sys, "\(s.name): remote input \(on ? "on" : "off")")
        scheduleSave()
    }
    var controllers: [MIDIEndpointInfo] { remoteCandidates.filter { isRemoteEnabled($0) } }
    var hasIAC: Bool { destinations.contains { $0.isIAC } }
    var output: MIDIEndpointInfo? { destinations.first { $0.uniqueID == config.outputUniqueID } }

    // MARK: - MIDI setup

    private func startMIDI() {
        engine.onSetupChanged = { [weak self] in self?.refreshEndpoints(announce: true) }
        engine.onReceive = { [weak self] src, msgs in self?.handleIncoming(src, msgs) }
        let s = engine.start()
        if s != noErr {
            midiError = "CoreMIDI failed to start (OSStatus \(s))"
            append(.sys, midiError!)
            return
        }
        refreshEndpoints(announce: false)
        append(.sys, "MIDI ready. Output: \(output?.name ?? "none") · Remote inputs: \(controllers.map(\.name).joined(separator: ", ").ifEmpty("none"))")
    }

    func refreshEndpoints(announce: Bool) {
        destinations = engine.destinations()
        sources = engine.sources()
        engine.syncSources(sources)

        // Auto-pick the first IAC bus if nothing chosen yet (or saved one is gone and we only know it by name).
        if output == nil {
            if let byName = destinations.first(where: { $0.name == config.outputName }) {
                setOutput(byName.uniqueID)
            } else if config.outputUniqueID == nil, let iac = destinations.first(where: \.isIAC) {
                setOutput(iac.uniqueID)
            }
        }

        let names = Set(controllers.map(\.name))
        if announce {
            for n in names.subtracting(knownSourceNames) { append(.sys, "Remote input connected: \(n)") }
            for n in knownSourceNames.subtracting(names) { append(.sys, "Remote input disconnected: \(n)") }
        }
        knownSourceNames = names
    }

    func setOutput(_ uid: Int32?) {
        config.outputUniqueID = uid
        config.outputName = destinations.first { $0.uniqueID == uid }?.name
        lastSent.removeAll()
        delivered.removeAll()   // whatever listens on the new output hasn't received anything yet
        scheduleSave()
    }

    /// Why nothing can be sent right now (nil = there is a MIDI output). Shown on stage in SHOW mode.
    var outputProblem: String? {
        if testOutput != nil || output != nil { return nil }
        if let midiError { return midiError }
        return config.outputName.map { "“\($0)” is offline" } ?? "No MIDI output is chosen"
    }

    // MARK: - Sending

    private func send(_ m: MIDIMsg, label: String) {
        let s: OSStatus
        if let testOutput {
            s = testOutput(m)
        } else if let out = output {
            s = engine.send(m, to: out.ref)
        } else {
            append(.sys, "No output — dropped \(m.summary)  \(label)")
            return
        }
        delivered[m.control] = s == noErr ? m.controlValue : nil
        append(.out, "\(m.summary)  [\(m.hex)]  \(label)" + (s == noErr ? "" : "  ⚠︎ err \(s)"))
    }

    private func sendParam(_ def: ParamDef, _ value: Double, force: Bool) {
        guard def.enabled else { return }
        let m = def.message(for: value)
        if !force, lastSent[def.id] == m.d2 { return }   // de-dupe slider drags
        lastSent[def.id] = m.d2
        send(m, label: "\(def.name) = \(def.display(value))")
    }

    // MARK: - Mode

    var mode: AppMode { config.mode ?? .preset }
    var isLive: Bool { mode == .show }

    func setMode(_ m: AppMode) {
        guard m != mode else { return }
        config.mode = m
        lastSent.removeAll()   // first live change after switching is always sent
        append(.sys, m == .show
               ? "SHOW mode — parameter changes and preset switches are sent live"
               : "PRESET mode — editing only, nothing is sent until you press Test")
        scheduleSave()
    }

    /// Sends the selected preset once. Used by the Test button (preset mode), Send (show mode),
    /// ⌘R and the remote "Resend" action. Throttled so repeated presses can't flood the bus.
    func sendCurrent() {
        guard let p = isLive ? selectedPreset : editingPreset else { return }
        let now = Date()
        guard now.timeIntervalSince(lastFullSend) > 0.25 else { return }
        lastFullSend = now
        sendPreset(p, test: !isLive)
    }

    func sendPreset(_ p: Preset, test: Bool = false) {
        append(.sys, "\(test ? "Test send" : "Recall") “\(p.name)” → \(output?.name ?? "no output")")
        if let pc = p.programChange {
            send(.program(pc, channel: config.programChangeChannel), label: "Program Change")
        }
        for def in config.params {
            sendParam(def, p.values[def.id] ?? def.defaultValue, force: true)
        }
    }

    func resend() { sendCurrent() }

    /// Everything recalling a preset sends, in order (see sendPreset).
    private func messages(for p: Preset) -> [MIDIMsg] {
        (p.programChange.map { [.program($0, channel: config.programChangeChannel)] } ?? [])
            + config.params.filter(\.enabled).map { $0.message(for: p.values[$0.id] ?? $0.defaultValue) }
    }

    /// SHOW mode: the song on screen isn't what was last sent to Auto-Tune — after entering SHOW mode
    /// or opening a setlist (neither sends anything), or when sending it failed.
    var currentSongNotSent: Bool {
        guard isLive, let p = selectedPreset else { return false }
        // Per control, the last message wins (two parameters could share a CC).
        let wanted = messages(for: p).reduce(into: [MIDIControl: UInt8]()) { $0[$1.control] = $1.controlValue }
        return wanted.contains { delivered[$0.key] != $0.value }
    }

    func sendRaw(cc: Int, value: Int, channel: Int) {
        send(.cc(cc, UInt8(clamping: value), channel: channel), label: "Test")
    }

    // MARK: - Presets

    /// Makes a song of the current setlist the current one. In SHOW mode that recalls it (sends MIDI).
    func select(_ id: UUID?) {
        guard let id, id != selectedID, setlistIDs.contains(id) else { return }   // never deselect
        selectedID = id
        rememberSelection()
        if isLive, let p = selectedPreset { sendPreset(p) }
    }

    /// Selects a preset in the All Presets tab (for editing; never sends anything).
    func selectInLibrary(_ id: UUID?) {
        guard let id, let p = preset(id) else { return }
        libraryID = id
        if !libraryArtist.includes(p) { libraryArtist = .all }
    }

    /// The list's own selection (one or several). Clicking empty space doesn't deselect.
    func selectInLibrary(_ ids: Set<UUID>) {
        let known = ids.filter { preset($0) != nil }
        if !known.isEmpty { libraryIDs = known }
    }

    func next() {
        let ids = setlistIDs
        guard !ids.isEmpty else { return }
        let i = selectedIndex.map { min($0 + 1, ids.count - 1) } ?? 0
        go(to: ids[i])
    }

    func previous() {
        let ids = setlistIDs
        guard !ids.isEmpty else { return }
        let i = selectedIndex.map { max($0 - 1, 0) } ?? 0
        go(to: ids[i])
    }

    func first() { go(to: setlistIDs.first) }

    /// Next / previous / first. If that is the song already on screen and it hasn't been sent yet
    /// (e.g. "first" right after entering SHOW mode), sends it.
    private func go(to id: UUID?) {
        if id != nil, id == selectedID, currentSongNotSent { sendCurrent() } else { select(id) }
    }

    /// Puts a new or duplicated preset where the user is working: in the All Presets tab only into
    /// the library; otherwise also into the setlist, after the current song, as the current song.
    private func place(_ p: Preset, libraryAfter anchor: UUID?) {
        let at = anchor.flatMap { a in library.firstIndex { $0.id == a } }.map { $0 + 1 } ?? library.count
        library.insert(p, at: at)
        if editingLibrary || currentSetlist == nil {
            sidebarTab = .library
            libraryID = p.id
        } else {
            addToSetlist([p.id], after: selectedID)
            select(p.id)
        }
        scheduleSave()
    }

    /// The All Presets tab is the one being edited.
    private var editingLibrary: Bool { !isLive && sidebarTab == .library }

    /// New preset. Not in SHOW mode: it would go into the show and be recalled live.
    func addPreset() {
        guard !isLive else { return }
        var p = Preset.fromDefaults("Preset \(library.count + 1)", params: config.params)
        p.artist = (editingLibrary ? libraryArtist.artistName : setlistArtist) ?? ""
        place(p, libraryAfter: nil)
    }

    /// Copies the preset being edited (with " copy" added to its name).
    func duplicatePreset() {
        guard !isLive, var p = editingPreset else { return }
        let source = p.id
        p.id = UUID()
        p.name = Preset.clampName(String(p.name.prefix(Preset.maxNameLength - 5)) + " copy")
        place(p, libraryAfter: source)
    }

    /// The − button: removes the current song from the setlist (Setlist tab) or deletes the selected
    /// preset everywhere (All Presets tab — the UI asks first when it's used in a setlist).
    func deleteSelected() {
        if editingLibrary { deletePresets(libraryIDs) } else { removeFromSetlist(selectedID) }
    }

    /// Takes a song out of the current setlist. The preset itself stays in All Presets.
    /// In SHOW mode the current song can't be removed: the next one would be recalled live.
    func removeFromSetlist(_ id: UUID?) {
        guard let id, let name = currentSetlist, let i = setlistOrder[name]?.firstIndex(of: id) else { return }
        guard !(isLive && id == selectedID) else { return }
        setlistOrder[name]!.remove(at: i)
        markDirty(name)
        if selectedID == id {
            selectedID = nil
            let ids = setlistIDs
            if !ids.isEmpty { select(ids[min(i, ids.count - 1)]) }
        }
        append(.sys, "Removed “\(preset(id)?.name ?? "?")” from “\(name)”")
        scheduleSave()
    }

    /// Deletes a preset from the library and from every setlist it's in.
    func deletePreset(_ id: UUID?) { if let id { deletePresets([id]) } }

    func deletePresets(_ ids: Set<UUID>) {
        let gone = library.filter { ids.contains($0.id) }
        guard !gone.isEmpty else { return }
        let listIndex = libraryShownIDs.firstIndex(where: ids.contains) ?? 0
        let wasCurrentSong = selectedID.map(ids.contains) ?? false
        let songIndex = setlistIDs.prefix(selectedIndex ?? 0).filter { !ids.contains($0) }.count
        for (setlist, order) in setlistOrder where order.contains(where: ids.contains) {
            setlistOrder[setlist] = order.filter { !ids.contains($0) }
            markDirty(setlist)
        }
        library.removeAll { ids.contains($0.id) }
        dropEmptyArtistFilter()
        libraryIDs.subtract(ids)
        if libraryIDs.isEmpty {
            // The preset that took its place in the list (the new last one if it was last).
            let shown = libraryShownIDs
            libraryID = shown.isEmpty ? nil : shown[min(listIndex, shown.count - 1)]
        }
        if wasCurrentSong {
            selectedID = nil
            let songs = setlistIDs
            if !songs.isEmpty { select(songs[min(songIndex, songs.count - 1)]) }
        }
        append(.sys, gone.count == 1 ? "Deleted preset “\(gone[0].name)”" : "Deleted \(gone.count) presets")
        scheduleSave()
    }

    /// Adds presets to the current setlist after `after` (at the end if nil or not in the list).
    /// Presets already in it are skipped. Never changes the current song in SHOW mode (nothing is
    /// sent); in PRESET mode an empty setlist gets its first song selected. Returns the ids added.
    @discardableResult
    func addToSetlist(_ ids: [UUID], after: UUID?) -> [UUID] {
        guard let name = currentSetlist else { return [] }
        var order = setlistOrder[name] ?? []
        let new = ids.reduce(into: [UUID]()) { acc, id in
            if !order.contains(id), !acc.contains(id), library.contains(where: { $0.id == id }) { acc.append(id) }
        }
        guard !new.isEmpty else { return [] }
        let at = after.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? order.count
        order.insert(contentsOf: new, at: at)
        setlistOrder[name] = order
        markDirty(name)
        if selectedID == nil && !isLive { selectedID = new[0]; rememberSelection() }
        scheduleSave()
        return new
    }

    func movePresets(from: IndexSet, to: Int) {
        guard let name = currentSetlist else { return }
        setlistOrder[name]?.move(fromOffsets: from, toOffset: to)
        markDirty(name)
        scheduleSave()
    }

    /// Edits the preset shown in the editor (`editingPreset`). The change shows up in every setlist.
    func updateSelected(_ change: (inout Preset) -> Void) {
        guard let i = library.firstIndex(where: { $0.id == editingID }) else { return }
        change(&library[i])
        scheduleSave()
    }

    func value(_ def: ParamDef) -> Double {
        editingPreset?.values[def.id] ?? def.defaultValue
    }

    func setValue(_ def: ParamDef, _ v: Double) {
        guard let i = library.firstIndex(where: { $0.id == editingID }) else { return }
        let c = def.clamp(v)
        library[i].values[def.id] = c
        if isLive && editingID == selectedID { sendParam(def, c, force: false) }
        scheduleSave()
    }

    // MARK: - Param mapping edits

    func updateParam(_ id: String, _ change: (inout ParamDef) -> Void) {
        guard let i = config.params.firstIndex(where: { $0.id == id }) else { return }
        change(&config.params[i])
        lastSent[id] = nil
        scheduleSave()
    }

    /// One MIDI channel for all Auto-Tune parameters (stored per param for config compatibility).
    var paramChannel: Int { config.params.first?.channel ?? 1 }

    func setParamChannel(_ ch: Int) {
        let ch = min(max(ch, 1), 16)
        for i in config.params.indices { config.params[i].channel = ch }
        lastSent.removeAll()
        append(.sys, "MIDI channel for all parameters → \(ch)")
        scheduleSave()
    }

    func resetParamMap() {
        let ch = paramChannel
        config.params = ParamDef.autoTuneDefaults
        for i in config.params.indices { config.params[i].channel = ch }   // keep the chosen channel
        lastSent.removeAll()
        scheduleSave()
        append(.sys, "Parameter CC map reset to defaults")
    }

    // MARK: - Remote / incoming

    private func handleIncoming(_ src: MIDIEndpointRef, _ msgs: [MIDIMsg]) {
        let info = sources.first { $0.ref == src }
        let name = info?.name ?? "?"
        // Input is only ever used to trigger mapped actions — nothing is forwarded to the output.
        guard let info else { return }
        if isOutputBus(info) {
            // Our own output echoing back on the bus: monitor only, never remote input (no feedback loop).
            if config.showBusEcho { for m in msgs { append(.bus, "\(name)  \(m.summary)  [\(m.hex)]") } }
            return
        }
        guard isRemoteEnabled(info) else { return }
        for m in msgs {
            if config.showIncoming { append(.inp, "\(name)  \(m.summary)  [\(m.hex)]") }
            if let action = learning {
                guard let trig = MIDITrigger(m) else { continue }   // don't learn from a Note Off
                // Steal the trigger from any other action so one button = one action.
                for (k, t) in config.mappings where t == trig { config.mappings[k] = nil }
                config.mappings[action.rawValue] = trig
                learning = nil
                append(.sys, "Mapped \(trig.label) → \(action.label) (\(behavior(for: action).label))")
                scheduleSave()
                continue
            }
            guard let ev = MIDITrigger.event(m) else { continue }
            for action in RemoteAction.allCases where config.mappings[action.rawValue] == ev.trigger {
                switch behavior(for: action) {
                case .momentary:
                    if ev.on { perform(action) }          // release ignored
                case .toggle:
                    if action == .toggleBypass {
                        setBypassFromRemote(ev.on)        // follow the latching button's state
                    } else if action == .openAutoTune {
                        setAutoTuneWindow(ev.on)          // button on = shown, off = hidden
                    } else {
                        perform(action)                   // every press (on or off) acts
                    }
                }
            }
        }
    }

    func perform(_ a: RemoteAction) {
        switch a {
        case .next: next()
        case .previous: previous()
        case .resend: resend()
        case .first: first()
        case .toggleBypass: toggleBypass()
        case .openAutoTune: toggleAutoTuneWindow()
        }
    }

    func clearMapping(_ a: RemoteAction) {
        config.mappings[a.rawValue] = nil
        scheduleSave()
    }

    // MARK: - UAD Console bypass (via UA Mixer Engine, TCP 4710)

    private func startConsole() {
        console.onLog = { [weak self] in self?.append(.uac, $0) }
        console.onState = { [weak self] s in
            guard let self else { return }
            self.consoleState = s
            if s != .connected { self.autoTunes = []; self.bypassStates = [:] }
        }
        console.onInstances = { [weak self] list in
            guard let self else { return }
            self.autoTunes = list
            let paths = Set(list.map(\.bypassPath))
            self.bypassStates = self.bypassStates.filter { paths.contains($0.key) }
            self.append(.uac, "Found \(list.count) Auto-Tune instance(s); bypass targets: " +
                        self.bypassTargets.map(\.label).joined(separator: ", ").ifEmpty("none"))
            self.console.watch(self.bypassTargets)
        }
        console.onBypass = { [weak self] path, on in
            guard let self else { return }
            let old = self.bypassStates[path]
            self.bypassStates[path] = on
            if let old, old != on, let inst = self.autoTunes.first(where: { $0.bypassPath == path }) {
                self.append(.uac, "\(inst.label)  Bypass → \(on ? "On" : "Off")")
            }
        }
        console.start()
        startAutoTuneWindowPolling()
    }

    func rescanConsole() { console.discover() }

    var bypassTargets: [UAConsoleClient.Instance] {
        if let sel = config.bypassTargets { return autoTunes.filter { sel.contains($0.effectPath) } }
        let online = autoTunes.filter(\.deviceOnline)
        return online.isEmpty ? autoTunes : online
    }

    func isBypassTarget(_ i: UAConsoleClient.Instance) -> Bool {
        bypassTargets.contains(i)
    }

    func setBypassTarget(_ i: UAConsoleClient.Instance, _ on: Bool) {
        var sel = Set(bypassTargets.map(\.effectPath))
        if on { sel.insert(i.effectPath) } else { sel.remove(i.effectPath) }
        config.bypassTargets = autoTunes.map(\.effectPath).filter(sel.contains)
        console.watch(bypassTargets)
        scheduleSave()
    }

    /// Why bypass / plug-in window actions can't run right now (nil = they can).
    var consoleUnavailableReason: String? {
        if consoleState != .connected { return "UAD Console not reachable" }
        if bypassTargets.isEmpty { return "No Auto-Tune instance selected" }
        return nil
    }

    var bypassStatus: BypassStatus {
        let t = bypassTargets
        guard consoleUnavailableReason == nil else { return .unavailable }
        let on = t.filter { bypassStates[$0.bypassPath] == true }.count
        return on == 0 ? .active : on == t.count ? .bypassed : .mixed
    }

    func behavior(for a: RemoteAction) -> TriggerBehavior {
        config.remoteBehaviors?[a.rawValue] ?? .momentary
    }

    func setBehavior(_ b: TriggerBehavior, for a: RemoteAction) {
        var d = config.remoteBehaviors ?? [:]
        d[a.rawValue] = b
        config.remoteBehaviors = d
        append(.sys, "\(a.label): \(b.label)")
        scheduleSave()
    }

    /// Toggle-button bypass: on = bypassed, off = active (absolute, so the controller LED stays in sync).
    private func setBypassFromRemote(_ on: Bool) {
        if let why = consoleUnavailableReason { append(.uac, "Bypass: \(why)"); return }
        setBypass(on)
    }

    func toggleBypass() {
        if let why = consoleUnavailableReason { append(.uac, "Bypass: \(why)"); return }
        setBypass(bypassStatus != .bypassed)
    }

    // MARK: - Auto-Tune plug-in window (UAD Console, via Accessibility)

    enum AutoTuneWindowProblem: Equatable {
        case unavailable(String)   // Console not reachable / no Auto-Tune selected
        case needsPermission
        case failed(String)        // the click itself didn't work

        var text: String {
            switch self {
            case .unavailable(let why), .failed(let why): return why
            case .needsPermission: return "Allow ATPresets in System Settings › Privacy & Security › Accessibility, then try again"
            }
        }
    }

    /// Last problem showing/hiding the window (shown under the button); nil after a success.
    /// Precondition problems clear themselves once the precondition holds again.
    private(set) var autoTuneWindowProblem: AutoTuneWindowProblem?
    /// Whether an Auto-Tune target's window is open in Console (polled, so it follows manual clicks too).
    private(set) var autoTuneWindowOpen = false
    /// Mirrors AXIsProcessTrusted() (polled — the system doesn't notify), so views update when it changes.
    private(set) var accessibilityTrusted = ConsoleWindowOpener.isTrusted
    @ObservationIgnored private var autoTuneWindowPoll: Timer?
    @ObservationIgnored private var autoTuneWindowPollInFlight = false

    var autoTuneWindowTargets: [ConsoleWindowOpener.Target] {
        bypassTargets.map {
            ConsoleWindowOpener.Target(stripName: $0.stripName, slot: $0.slot, layout: $0.stripLayout,
                                       device: $0.stripDevice, index: $0.stripIndex)
        }
    }

    /// Show/hide toggle for the Auto-Tune window (button, ⌘U, momentary remote button).
    func toggleAutoTuneWindow() { setAutoTuneWindow(nil) }

    /// nil = toggle; true = show (or bring to front); false = hide. Latching remote buttons pass their state.
    func setAutoTuneWindow(_ visible: Bool?) {
        if let why = consoleUnavailableReason {
            autoTuneWindowProblem = .unavailable(why)
            append(.uac, "Auto-Tune window: \(why)")
            return
        }
        accessibilityTrusted = ConsoleWindowOpener.isTrusted
        guard accessibilityTrusted else {
            ConsoleWindowOpener.requestTrust()
            autoTuneWindowProblem = .needsPermission
            append(.uac, "Auto-Tune window: Accessibility permission needed")
            return
        }
        let mode: ConsoleWindowOpener.Mode
        switch visible {
        case nil: mode = .toggle
        case true?: mode = .show
        case false?: mode = .hide
        }
        ConsoleWindowOpener.perform(autoTuneWindowTargets, mode: mode) { [weak self] outcomes in
            MainActor.assumeIsolated {
                guard let self else { return }
                var problem: AutoTuneWindowProblem?
                for o in outcomes {
                    switch o {
                    case .opened(let t): self.append(.uac, "Auto-Tune window “\(t)” shown")
                    case .raised(let t): self.append(.uac, "Auto-Tune window “\(t)” brought to front")
                    case .closed(let t): self.append(.uac, "Auto-Tune window “\(t)” hidden")
                    case .failed(let why): self.append(.uac, "⚠︎ Auto-Tune window: \(why)"); problem = .failed(why)
                    }
                }
                self.autoTuneWindowProblem = problem
                self.refreshAutoTuneWindowState()
            }
        }
    }

    /// Drops a precondition problem once that precondition holds again (a failed click stays until the next try).
    func clearResolvedAutoTuneWindowProblem() {
        switch autoTuneWindowProblem {
        case .unavailable?: if consoleUnavailableReason == nil { autoTuneWindowProblem = nil }
        case .needsPermission?: if accessibilityTrusted { autoTuneWindowProblem = nil }
        case .failed?, nil: break
        }
    }

    /// Cheap check (window titles only) so the button label matches what's on screen.
    /// Skipped while the previous check is still running (Console busy), so checks never pile up.
    func refreshAutoTuneWindowState() {
        let trusted = ConsoleWindowOpener.isTrusted
        if accessibilityTrusted != trusted { accessibilityTrusted = trusted }
        clearResolvedAutoTuneWindowProblem()
        guard consoleUnavailableReason == nil else {
            if autoTuneWindowOpen { autoTuneWindowOpen = false }
            return
        }
        guard !autoTuneWindowPollInFlight else { return }
        autoTuneWindowPollInFlight = true
        ConsoleWindowOpener.openTargets(autoTuneWindowTargets) { [weak self] open in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.autoTuneWindowPollInFlight = false
                guard let open else { return }
                let now = !open.isEmpty
                if self.autoTuneWindowOpen != now { self.autoTuneWindowOpen = now }
            }
        }
    }

    private func startAutoTuneWindowPolling() {
        autoTuneWindowPoll?.invalidate()
        autoTuneWindowPoll = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAutoTuneWindowState() }
        }
    }

    func setBypass(_ on: Bool) {
        let targets = bypassTargets
        for i in targets {
            console.setBypass(i, on)
            append(.uac, "set \(i.label)  Bypass = \(on ? "On" : "Off")")
        }
        verifyBypass(targets, on, attempt: 1)
    }

    /// Something else in Console (e.g. an open plug-in window) can write Bypass back right after we set
    /// it. So read every target back and re-send to any that didn't follow, up to `bypassMaxRetries`.
    /// A newer press cancels an older verification.
    private func verifyBypass(_ targets: [UAConsoleClient.Instance], _ on: Bool, attempt: Int) {
        bypassVerifyWork?.cancel()
        bypassVerifyGen += 1
        let gen = bypassVerifyGen
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, gen == self.bypassVerifyGen else { return }
                for t in targets { self.console.refreshBypass(t) }       // fresh values, not just pushed updates
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, gen == self.bypassVerifyGen else { return }
                        let wrong = targets.filter { self.bypassStates[$0.bypassPath] != on }
                        guard !wrong.isEmpty else { return }
                        if attempt > Self.bypassMaxRetries {
                            for t in wrong {
                                self.append(.uac, "⚠︎ \(t.label) did not follow Bypass = \(on ? "On" : "Off") — something else in UAD Console keeps changing it (open plug-in window?)")
                            }
                            return
                        }
                        for t in wrong {
                            self.console.setBypass(t, on)
                            self.append(.uac, "retry \(attempt): \(t.label)  Bypass = \(on ? "On" : "Off")  (was changed back)")
                        }
                        self.verifyBypass(targets, on, attempt: attempt + 1)
                    }
                }
            }
        }
        bypassVerifyWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    // MARK: - Monitor

    func append(_ dir: LogLine.Dir, _ text: String) {
        if monitorPaused && dir != .sys { return }
        logSeq += 1
        log.append(LogLine(id: logSeq, time: timeFormatter.string(from: Date()), dir: dir, text: text))
        if log.count > Self.maxLogLines { log.removeFirst(log.count - Self.maxLogLines + 300) }
    }

    func clearLog() { log.removeAll() }

    /// The log keeps recording while the monitor is hidden, so nothing is lost when it is shown again.
    /// Remembered per mode: PRESET defaults to shown, SHOW defaults to collapsed.
    var showMonitor: Bool {
        get { isLive ? config.showModeMonitorShown == true : config.monitorHidden != true }
        set {
            if isLive { config.showModeMonitorShown = newValue } else { config.monitorHidden = !newValue }
            scheduleSave()
        }
    }

    // MARK: - Persistence  (~/Library/Application Support/ATPresets)

    static let dir: URL = {
        // Test hook: ATPRESETS_DATA_DIR redirects all storage (used by --selftest).
        if let custom = ProcessInfo.processInfo.environment["ATPRESETS_DATA_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("ATPresets", isDirectory: true)
    }()
    private static var presetsURL: URL { dir.appendingPathComponent("presets.json") }
    private static var configURL: URL { dir.appendingPathComponent("config.json") }

    private func load() {
        let dec = JSONDecoder()
        var configDamaged = false
        if let d = try? Data(contentsOf: Self.configURL), let c = try? dec.decode(AppConfig.self, from: d) {
            config = c
        } else {
            configDamaged = FileManager.default.fileExists(atPath: Self.configURL.path)
        }
        if ParamDef.migrateParamDefs(&config.params) {
            append(.sys, "Parameter list updated: Key and Scale send Auto-Tune's own CC values; parameters Auto-Tune can't map over MIDI were removed")
            scheduleSave()
        }
        config.mode = .preset   // always start in PRESET mode (editing, nothing sent)

        // The library (presets.json). Before format 3 this was the working setlist.
        var oldWorkingList: [UUID]?        // set when upgrading from a pre-3 presets.json
        var oldSelection: UUID?
        let fresh: Bool
        let presetsFileExists = FileManager.default.fileExists(atPath: Self.presetsURL.path)
        if let d = try? Data(contentsOf: Self.presetsURL), let lib = try? dec.decode(PresetLibrary.self, from: d) {
            fresh = false
            library = dedupedIDs(upgraded(lib.presets, from: lib.format).map(Self.sanitized))
            if (lib.format ?? 1) < 3 {
                oldWorkingList = library.map(\.id)
                oldSelection = lib.selectedID
            }
            if (lib.format ?? 1) < PresetFormat.current { scheduleSave() }   // rewrite in the current format
        } else {
            // First launch (or presets.json can't be read): start empty — no example presets.
            fresh = true
            library = []
        }

        // Setlists. Old files with their own preset copies are merged into the library.
        let files = ((try? FileManager.default.contentsOfDirectory(at: Self.setlistsDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let setlistDec = JSONDecoder(); setlistDec.dateDecodingStrategy = .iso8601
        var oldSetlists: [String] = []
        var parsed: [(name: String, file: SetlistFile)] = []
        for url in files {
            guard let d = try? Data(contentsOf: url), let file = try? setlistDec.decode(SetlistFile.self, from: d) else {
                append(.sys, "Could not read setlist “\(url.lastPathComponent)” — left as it is")
                unreadableSetlists.append(url.deletingPathExtension().lastPathComponent)
                continue
            }
            parsed.append((url.deletingPathExtension().lastPathComponent, file))
            if file.presetIDs == nil { oldSetlists.append(url.deletingPathExtension().lastPathComponent) }
        }
        // presets.json damaged, or missing while setlists still list presets: the setlists would show
        // up empty. Keep a copy of everything and say so (setlist files are only rewritten when edited).
        let setlistsNeedLibrary = parsed.contains { !($0.file.presetIDs ?? []).isEmpty }
        // config.json damaged: the next save would replace it with default settings. Same protection.
        var problems: [String] = []
        if presetsFileExists ? fresh : setlistsNeedLibrary {
            let what = presetsFileExists ? "could not be read" : "is missing"
            problems.append("Your presets file (presets.json) \(what), so ATPresets started without presets and your setlists look empty.")
            append(.sys, "⚠︎ presets.json \(what)")
        }
        if configDamaged {
            problems.append("Your settings file (config.json) could not be read, so ATPresets started with default settings. Check the CC Map, the MIDI output, the remote mapping and the current setlist before a show.")
            append(.sys, "⚠︎ config.json could not be read — using default settings")
        }
        if !problems.isEmpty {
            if backUp(as: "Before recovery") {
                problems.append("A copy of your files is in the data folder under Backups › “Before recovery”. To go back: quit ATPresets, then put a repaired or older copy of the file (e.g. from Time Machine) in the data folder.")
            } else {
                keepConfigFile = configDamaged
                problems.append("Your files could not be copied to Backups. Copy the data folder yourself before you change anything."
                                + (configDamaged ? " Until ATPresets is reopened, changed settings are not saved, so config.json stays as it is." : ""))
            }
            startupWarning = problems.joined(separator: "\n\n")
        }
        if oldWorkingList != nil || !oldSetlists.isEmpty { backUp(as: "Before All Presets upgrade") }
        let known = Set(library.map(\.id))
        for (name, file) in parsed {
            if let ids = file.presetIDs {
                var seen = Set<UUID>()
                let valid = ids.filter { known.contains($0) && seen.insert($0).inserted }
                // Ids of presets that don't exist are skipped here; the file keeps them until the
                // setlist is next changed (never rewritten just because of this).
                setlistOrder[name] = valid
            } else {
                let copies = upgraded(file.presets ?? [], from: file.format).map(Self.sanitized)
                setlistOrder[name] = LibraryMerge.merge(copies, into: &library)
                markDirty(name)
            }
            if let sel = file.selectedID { setlistSelection[name] = sel }
        }

        if let working = oldWorkingList {
            // 1.2 and earlier: the working list was the setlist being played. Keep playing it.
            if let cur = config.currentSetlist, let saved = setlistOrder[cur] {
                if working != saved && !working.isEmpty {
                    // It had unsaved changes: keep both versions.
                    let name = SetlistFile.uniqueName("\(cur) (unsaved changes)", taken: takenSetlistNames)
                    setlistOrder[name] = working
                    markDirty(name)
                    config.currentSetlist = name
                }
            } else if !working.isEmpty {
                let name = SetlistFile.uniqueName("My Setlist", taken: takenSetlistNames)
                setlistOrder[name] = working
                markDirty(name)
                config.currentSetlist = name
            }
            if let cur = config.currentSetlist, let sel = oldSelection { setlistSelection[cur] = sel }
            append(.sys, "Presets upgraded: All Presets now holds every preset (\(library.count)); setlists list songs from it")
            scheduleSave()
        }
        if let cur = config.currentSetlist, setlistOrder[cur] == nil { config.currentSetlist = nil }
        restoreSelection()
        libraryID = librarySorted().first?.id
        if !dirtySetlists.isEmpty { scheduleSave() }
    }

    private static func sanitized(_ p: Preset) -> Preset { p.limited() }

    /// A hand-edited presets.json could list an id twice; give the later ones new ids.
    private func dedupedIDs(_ presets: [Preset]) -> [Preset] {
        var seen = Set<UUID>()
        return presets.map { p in
            if seen.insert(p.id).inserted { return p }
            var p = p; p.id = UUID(); seen.insert(p.id); return p
        }
    }

    /// Copies presets.json, config.json and the Setlists folder to Backups/<label> <date>/ — before
    /// upgrading the files, or when presets.json or config.json can't be read. False if that failed.
    @discardableResult
    private func backUp(as label: String) -> Bool {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let dest = Self.dir.appendingPathComponent("Backups/\(label) \(f.string(from: Date()))", isDirectory: true)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            for name in ["presets.json", "config.json", "Setlists"] {
                let src = Self.dir.appendingPathComponent(name)
                if fm.fileExists(atPath: src.path) { try fm.copyItem(at: src, to: dest.appendingPathComponent(name)) }
            }
            append(.sys, "Backed up your presets and setlists to “Backups/\(dest.lastPathComponent)”")
            return true
        } catch {
            append(.sys, "Backup to “Backups/\(dest.lastPathComponent)” failed: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Setlists

    static var setlistsDir: URL { dir.appendingPathComponent("Setlists", isDirectory: true) }

    // Song-list import (File › Import Songs from File…, or drop a file on the window)
    /// The import waiting for review in the sheet (nil = no sheet).
    var importReview: SongImport?
    private(set) var importBusy = false
    var importError: String?
    /// Shown once after launch when presets.json or config.json couldn't be read (see load()).
    var startupWarning: String?
    /// config.json is damaged and couldn't be backed up: don't overwrite the only copy.
    @ObservationIgnored private var keepConfigFile = false
    /// Setlist files that couldn't be read: left alone, and their names stay taken.
    private(set) var unreadableSetlists: [String] = []
    var importDropTargeted = false

    var currentSetlist: String? { config.currentSetlist }
    var setlistTitle: String { config.currentSetlist ?? "No setlist" }
    var savedSetlists: [String] {
        setlistOrder.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func setlistURL(_ name: String) -> URL {
        setlistsDir.appendingPathComponent(name + ".json")
    }

    /// Every setlist name in use, including files that couldn't be read (never overwritten).
    var takenSetlistNames: [String] { savedSetlists + unreadableSetlists }

    func setlistExists(_ name: String) -> Bool {
        takenSetlistNames.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
            || FileManager.default.fileExists(atPath: Self.setlistURL(name).path)   // e.g. added while running
    }

    /// The name a new setlist made from an imported file gets (its file name, made unique).
    func importSetlistName(_ fileName: String) -> String {
        let base = SetlistFile.sanitizeName((fileName as NSString).deletingPathExtension) ?? "Imported setlist"
        return SetlistFile.uniqueName(base, taken: takenSetlistNames)
    }

    private func markDirty(_ name: String) { dirtySetlists.insert(name) }

    private func rememberSelection() {
        guard let name = currentSetlist else { return }
        setlistSelection[name] = selectedID
        markDirty(name)
        scheduleSave()
    }

    /// The current setlist's remembered song, or its first.
    private func restoreSelection() {
        let ids = setlistIDs
        let remembered = currentSetlist.flatMap { setlistSelection[$0] }
        selectedID = remembered.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
    }

    private func upgraded(_ presets: [Preset], from format: Int?) -> [Preset] {
        PresetFormat.upgrade(presets, from: format, scale: config.params.first { $0.id == "scale" })
    }

    /// A new, empty setlist that becomes the current one. nil if the name is empty or taken.
    @discardableResult
    func createSetlist(_ rawName: String, with ids: [UUID] = []) -> String? {
        guard let name = SetlistFile.sanitizeName(rawName), !setlistExists(name) else { return nil }
        setlistOrder[name] = []
        markDirty(name)
        switchTo(name)
        addToSetlist(ids, after: nil)
        append(.sys, "New setlist “\(name)”")
        return name
    }

    /// Makes a setlist the current one. Never sends MIDI by itself.
    @discardableResult
    func openSetlist(_ name: String) -> Bool {
        guard setlistOrder[name] != nil else {
            append(.sys, "Could not open setlist “\(name)”")
            return false
        }
        switchTo(name)
        append(.sys, "Opened setlist “\(name)” (\(setlistIDs.count) songs)")
        return true
    }

    private func switchTo(_ name: String) {
        config.currentSetlist = name
        restoreSelection()
        lastSent.removeAll()
        if !isLive { sidebarTab = .setlist }
        scheduleSave()
    }

    @discardableResult
    func renameSetlist(_ old: String, to rawName: String) -> Bool {
        guard let ids = setlistOrder[old], let name = SetlistFile.sanitizeName(rawName) else { return false }
        if name == old { return true }
        // Only a change of capitals may reuse the old name; anything else must be free.
        guard name.caseInsensitiveCompare(old) == .orderedSame || !setlistExists(name) else { return false }
        try? FileManager.default.removeItem(at: Self.setlistURL(old))
        dirtySetlists.remove(old)
        setlistOrder[old] = nil
        setlistOrder[name] = ids
        setlistSelection[name] = setlistSelection.removeValue(forKey: old)
        markDirty(name)
        if config.currentSetlist == old { config.currentSetlist = name }
        append(.sys, "Renamed setlist “\(old)” to “\(name)”")
        scheduleSave()
        return true
    }

    /// A copy of a setlist (same songs, same presets) that becomes the current one.
    @discardableResult
    func duplicateSetlist(_ source: String, as rawName: String) -> Bool {
        guard let ids = setlistOrder[source], createSetlist(rawName) != nil else { return false }
        setlistOrder[currentSetlist!] = ids
        restoreSelection()
        return true
    }

    /// Deletes a setlist (its presets stay in All Presets).
    func deleteSetlist(_ name: String) {
        guard setlistOrder[name] != nil else { return }
        try? FileManager.default.removeItem(at: Self.setlistURL(name))
        setlistOrder[name] = nil
        setlistSelection[name] = nil
        dirtySetlists.remove(name)
        if config.currentSetlist == name {
            config.currentSetlist = nil
            selectedID = nil
        }
        append(.sys, "Deleted setlist “\(name)” (its presets are still in All Presets)")
        scheduleSave()
    }

    /// Removes every song from the current setlist (the presets stay in All Presets).
    func clearSetlist() {
        guard let name = currentSetlist else { return }
        let n = setlistIDs.count
        setlistOrder[name] = []
        selectedID = nil
        markDirty(name)
        append(.sys, "Cleared \(n) songs from “\(name)”")
        scheduleSave()
    }

    // MARK: - Add Presets sheet

    /// Opens the searchable "Add Presets" sheet for the current setlist. New songs go after the
    /// current song (at the end if there is none), each after the previous one.
    func openPicker() {
        guard currentSetlist != nil else { return }
        picker = PresetPicker(insertAfter: selectedID, artist: setlistArtist.map { .artist($0) } ?? .all)
    }

    /// What the sheet lists for its search text.
    var pickerMatches: [Preset] { librarySorted(matching: picker?.search ?? "", artist: picker?.artist ?? .all) }
    /// How many more there'd be without its artist filter.
    var pickerHiddenMatches: Int {
        picker?.artist == .all ? 0 : librarySorted(matching: picker?.search ?? "").count - pickerMatches.count
    }

    /// Adds one preset from the sheet (keeps the order in which they were picked).
    func pickerAdd(_ id: UUID) {
        guard var pk = picker else { return }
        let added = addToSetlist([id], after: pk.insertAfter ?? setlistIDs.last)
        guard let last = added.last else { return }
        pk.insertAfter = last
        pk.added += 1
        picker = pk
    }

    /// Return in the search field: adds the highlighted match (or the first not yet in the setlist).
    /// With no match, creates a new preset named after the search text.
    func pickerSubmit() {
        guard let pk = picker else { return }
        let matches = pickerMatches
        if let h = pk.highlighted, matches.contains(where: { $0.id == h }), !isInCurrentSetlist(h) {
            pickerAdd(h)
        } else if let m = matches.first(where: { !isInCurrentSetlist($0.id) }) {
            pickerAdd(m.id)
        } else if matches.isEmpty {
            pickerCreate()
            return
        } else {
            NSSound.beep(); return
        }
        picker?.search = ""
        picker?.highlighted = nil
    }

    /// Creates a preset named after the search text (default settings) and adds it.
    func pickerCreate() {
        guard let pk = picker, let name = Optional(Preset.clampName(pk.search.trimmingCharacters(in: .whitespaces))), !name.isEmpty else { return }
        var p = Preset.fromDefaults(name, params: config.params)
        p.artist = pk.artist.artistName ?? ""
        library.append(p)
        pickerAdd(p.id)
        picker?.search = ""
        picker?.highlighted = nil
        append(.sys, "New preset “\(name)”")
        scheduleSave()
    }

    /// ↑ / ↓ in the search field: moves between the presets that can still be added.
    func pickerMoveHighlight(_ delta: Int) {
        guard let pk = picker else { return }
        let addable = pickerMatches.filter { !isInCurrentSetlist($0.id) }
        guard !addable.isEmpty else { return }
        // No highlight yet = the first addable one is (Return would add it).
        let i = pk.highlighted.flatMap { h in addable.firstIndex { $0.id == h } } ?? 0
        picker?.highlighted = addable[min(max(i + delta, 0), addable.count - 1)].id
    }

    // MARK: - Song-list import

    /// Reads a song-list file (text, Word, RTF, CSV, PDF or image) and opens the review sheet.
    /// Nothing changes until the import is confirmed with `applyImport()`.
    func beginImport(_ url: URL) async {
        guard !importBusy else { return }
        if url.pathExtension.lowercased() == PresetExportFile.fileExtension { importExportFile(url); return }
        importBusy = true
        defer { importBusy = false }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let read = try await Task.detached(priority: .userInitiated) { try SongListReader.read(url) }.value
            let songs = SongListParser.parse(read.text)
            guard !songs.isEmpty else {
                importError = "No song names were found in “\(url.lastPathComponent)”."
                return
            }
            var review = SongImport(fileName: url.lastPathComponent, songs: songs, usedOCR: read.usedOCR,
                                    target: presets.isEmpty ? .newSetlist : .currentSetlist, templateID: nil)
            review.artist = importArtist(fileName: url.deletingPathExtension().lastPathComponent, target: review.target)
            // Importing the same list twice shouldn't double every song: start those unticked.
            for i in review.songs.indices where isAlreadyIn(review, i) { review.songs[i].include = false }
            importReview = review
            append(.sys, "Read \(songs.count) lines from “\(url.lastPathComponent)”\(read.usedOCR ? " (text recognition)" : "")")
        } catch {
            importError = error.localizedDescription
        }
    }

    func cancelImport() { importReview = nil }

    /// A first guess at whose songs a file has: an artist you already have named in the file name
    /// ("LUNA festival.pdf"), or else the artist of the setlist the songs go into.
    private func importArtist(fileName: String, target: ImportTarget) -> String {
        func words(_ s: String) -> String {
            " " + s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ") + " "
        }
        let named = artists.filter { words($0) != "  " && words(fileName).contains(words($0)) }.max { $0.count < $1.count }
        return named ?? (target == .currentSetlist ? setlistArtist : nil) ?? ""
    }

    /// Song `i` of a review is already in the setlist it would go into.
    private func isAlreadyIn(_ r: SongImport, _ i: Int) -> Bool {
        r.target == .currentSetlist && isInSetlist(r.songs[i].name, artist: r.artist)
    }

    /// Changes where the reviewed songs go or whose they are. Songs that thereby turn out to be in the
    /// setlist already are unticked, and ticked again when they no longer are.
    func updateImport(target: ImportTarget? = nil, artist: String? = nil) {
        guard let old = importReview else { return }
        var new = old
        if let target { new.target = target }
        if let artist {
            let typed = Preset.cleanArtist(artist)
            new.artist = artists.first { Preset.sameArtist($0, typed) } ?? typed
        }
        for i in new.songs.indices {
            let was = isAlreadyIn(old, i), now = isAlreadyIn(new, i)
            if was != now { new.songs[i].include = !now }
        }
        importReview = new
    }

    private static func normalized(_ name: String) -> String { name.trimmingCharacters(in: .whitespaces).lowercased() }

    /// A preset with this name (ignoring case and surrounding spaces) is already in the current setlist,
    /// and isn't known to be another artist's.
    func isInSetlist(_ name: String, artist: String = "") -> Bool {
        let n = Self.normalized(name)
        return !n.isEmpty && presets.contains {
            Self.normalized($0.name) == n && (artist.isEmpty || $0.artist.isEmpty || Preset.sameArtist($0.artist, artist))
        }
    }

    /// The existing preset an imported song will use instead of creating a new one: same name, same
    /// artist, and the same key (or no key in the file). nil = a new preset is made.
    func existingPreset(for song: ImportedSong, artist: String? = nil) -> Preset? {
        let artist = artist ?? importReview?.artist ?? ""
        return sameName(song).first { p in
            Preset.sameArtist(p.artist, artist) && (song.key.map { keyMatches(p, $0) } ?? true)
        }
    }

    /// A preset with the song's name but another key or artist (a new preset is made; shown as a hint).
    func sameNameOtherPreset(_ song: ImportedSong) -> Preset? {
        guard existingPreset(for: song) == nil else { return nil }
        let all = sameName(song), artist = importReview?.artist ?? ""
        return all.first { Preset.sameArtist($0.artist, artist) } ?? all.first
    }

    private func sameName(_ song: ImportedSong) -> [Preset] {
        let n = Self.normalized(song.name)
        guard !n.isEmpty else { return [] }
        // Prefer one that's already in the current setlist.
        return library.filter { Self.normalized($0.name) == n }.sorted { isInCurrentSetlist($0.id) && !isInCurrentSetlist($1.id) }
    }

    private func keyMatches(_ p: Preset, _ key: SongKey) -> Bool {
        let probe = presetForImport(ImportedSong(name: "x", key: key, line: ""), template: p)
        return probe.values["key"] == p.values["key"] && probe.values["scale"] == p.values["scale"]
    }

    /// Option index of the Key parameter for a pitch class (matches "C#"/"Db" etc. by sound).
    static func keyOptionIndex(_ pitchClass: Int, in def: ParamDef) -> Int? {
        def.options.firstIndex { SongListParser.pitchClass(of: $0) == pitchClass }
    }

    /// Option index of "Major" / "Minor" in the Scale parameter.
    static func scaleOptionIndex(minor: Bool, in def: ParamDef) -> Int? {
        let want = minor ? "minor" : "major"
        return def.options.firstIndex { $0.lowercased() == want } ?? def.options.firstIndex { $0.lowercased().contains(want) }
    }

    /// The preset an imported song becomes: the template's (or default) settings, its name, artist, key.
    func presetForImport(_ song: ImportedSong, template: Preset?, artist: String = "") -> Preset {
        var p: Preset
        if let template {
            p = template
            p.id = UUID(); p.notes = ""; p.programChange = nil
        } else {
            p = Preset.fromDefaults("", params: config.params)
        }
        p.name = Preset.clampName(song.name.trimmingCharacters(in: .whitespaces))
        p.artist = artist
        if let k = song.key {
            if let def = config.params.first(where: { $0.id == "key" }), let i = Self.keyOptionIndex(k.pitchClass, in: def) {
                p.values[def.id] = Double(i)
            }
            if let def = config.params.first(where: { $0.id == "scale" }), let i = Self.scaleOptionIndex(minor: k.minor, in: def) {
                p.values[def.id] = Double(i)
            }
        }
        return p
    }

    /// Applies the reviewed import: songs that match an existing preset (name and key) use it, the
    /// others become new presets in All Presets; then they go into the chosen setlist. Never sends
    /// MIDI and never changes the current song in SHOW mode. Returns how many songs went in (songs
    /// already in the setlist, or listed twice in the file, don't count).
    @discardableResult
    func applyImport() -> Int {
        guard let imp = importReview else { return 0 }
        let template = imp.templateID.flatMap { preset($0) }
        let songs = imp.songs.filter { $0.include && !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        importReview = nil
        guard !songs.isEmpty else { return 0 }
        var ids: [UUID] = [], created = 0
        for song in songs {
            if let existing = existingPreset(for: song, artist: imp.artist) {
                ids.append(existing.id)
            } else {
                let p = presetForImport(song, template: template, artist: imp.artist)
                library.append(p); ids.append(p.id); created += 1
            }
        }
        let unique = ids.reduce(into: [UUID]()) { if !$0.contains($1) { $0.append($1) } }
        var target = imp.target
        if target == .currentSetlist && currentSetlist == nil { target = .newSetlist }
        let placed: Int
        switch target {
        case .currentSetlist:
            let added = addToSetlist(unique, after: nil)
            if !isLive, let first = added.first { selectedID = first; rememberSelection() }   // no recall
            placed = added.count
        case .newSetlist:
            createSetlist(importSetlistName(imp.fileName), with: unique)
            placed = setlistIDs.count
        case .libraryOnly:
            if !isLive { sidebarTab = .library; selectInLibrary(unique.first) }
            placed = unique.count
        }
        let where_ = target == .libraryOnly ? "All Presets" : "“\(setlistTitle)”"
        let skipped = songs.count - placed
        append(.sys, "Imported \(placed) song\(placed == 1 ? "" : "s") from “\(imp.fileName)” into \(where_) (\(created) new preset\(created == 1 ? "" : "s"))"
               + (skipped > 0 ? "; \(skipped) skipped (already in the setlist or listed twice)" : ""))
        scheduleSave()
        return placed
    }

    // MARK: - Export files (.atpresets)

    enum ExportScope { case everything, setlist(String), presets(Set<UUID>) }

    /// Set when an export file has presets or setlists that are here in another version: the user
    /// chooses, then `finishImport` runs.
    var pendingImport: PendingPresetImport?
    /// What an import of an export file did, shown once.
    var importSummary: String?

    func exportFile(_ scope: ExportScope) -> PresetExportFile {
        switch scope {
        case .everything:
            return PresetExportFile(presets: librarySorted(),
                                    setlists: savedSetlists.map { .init(name: $0, presetIDs: setlistOrder[$0] ?? []) })
        case .setlist(let name):
            let ids = setlistOrder[name] ?? []
            return PresetExportFile(presets: ids.compactMap { preset($0) }, setlists: [.init(name: name, presetIDs: ids)])
        case .presets(let ids):
            return PresetExportFile(presets: librarySorted().filter { ids.contains($0.id) })
        }
    }

    func export(_ scope: ExportScope, to url: URL) throws {
        let file = exportFile(scope)
        try file.encoded().write(to: url, options: .atomic)
        append(.sys, "Exported \(Self.counts(file.presets.count, file.setlists.count)) to “\(url.lastPathComponent)”")
    }

    private static func counts(_ presets: Int, _ setlists: Int) -> String {
        "\(presets) preset\(presets == 1 ? "" : "s")" + (setlists > 0 ? " and \(setlists) setlist\(setlists == 1 ? "" : "s")" : "")
    }

    /// Imports a file made with Export. When something in it is here in another version, asks first
    /// (`pendingImport`); otherwise it only adds.
    private func importExportFile(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let file = try PresetExportFile.decode(Data(contentsOf: url))
            let r = merge(file, .keepBoth)
            if r.hasConflicts {
                pendingImport = PendingPresetImport(fileName: url.lastPathComponent, file: file,
                                                    presetConflicts: r.presetConflicts, setlistConflicts: r.setlistConflicts)
            } else {
                apply(r, from: url.lastPathComponent)
            }
        } catch {
            importError = error.localizedDescription
        }
    }

    private func merge(_ file: PresetExportFile, _ mode: PresetImportMerge.Mode) -> PresetImportMerge.Result {
        PresetImportMerge.merge(file, library: library, setlists: setlistOrder, takenNames: takenSetlistNames, mode: mode)
    }

    /// Carries out a pending import the way the user chose.
    func finishImport(_ pending: PendingPresetImport, _ mode: PresetImportMerge.Mode) {
        pendingImport = nil
        if mode == .replace {
            saveNow()
            guard backUp(as: "Before import") else {
                importError = "Nothing was imported: your presets could not be backed up first."
                return
            }
        }
        apply(merge(pending.file, mode), from: pending.fileName)
    }

    /// Never sends MIDI, and leaves the song on stage alone in SHOW mode.
    private func apply(_ r: PresetImportMerge.Result, from fileName: String) {
        library = r.library
        for s in r.setlists { setlistOrder[s.name] = s.ids; markDirty(s.name) }
        dropEmptyArtistFilter()
        if !isLive {
            if r.setlists.count == 1 || (currentSetlist == nil && !r.setlists.isEmpty) {
                switchTo(r.setlists[0].name)
            } else if r.setlists.isEmpty {
                sidebarTab = .library
            }
        }
        if selectedIndex == nil { restoreSelection() }        // the current setlist was replaced
        if libraryIDs.isEmpty { libraryID = libraryShownIDs.first }
        let newSetlists = r.setlists.count - r.replacedSetlists
        var parts: [String] = []
        if r.added + newSetlists > 0 { parts.append("Added \(Self.counts(r.added, newSetlists)).") }
        if r.replaced + r.replacedSetlists > 0 { parts.append("Replaced \(Self.counts(r.replaced, r.replacedSetlists)).") }
        if parts.isEmpty {
            parts = ["Nothing new: you already have everything in this file."]
        } else if r.unchanged > 0 {
            parts.append("You already had \(Self.counts(r.unchanged, 0)).")
        }
        let summary = parts.joined(separator: " ")
        importSummary = summary
        append(.sys, "Imported “\(fileName)”: \(summary)")
        scheduleSave()
    }

    func revealSetlistsFolder() {
        try? FileManager.default.createDirectory(at: Self.setlistsDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Self.setlistsDir)
    }

    func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.saveNow() } }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    func saveNow() {
        saveWork?.cancel(); saveWork = nil
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
            try enc.encode(PresetLibrary(presets: library)).write(to: Self.presetsURL, options: .atomic)
            if !keepConfigFile { try enc.encode(config).write(to: Self.configURL, options: .atomic) }
            if !dirtySetlists.isEmpty {
                try FileManager.default.createDirectory(at: Self.setlistsDir, withIntermediateDirectories: true)
                let senc = JSONEncoder(); senc.outputFormatting = [.prettyPrinted, .sortedKeys]; senc.dateEncodingStrategy = .iso8601
                for name in dirtySetlists.sorted() {
                    guard let ids = setlistOrder[name] else { continue }
                    let file = SetlistFile(name: name, presetIDs: ids, selectedID: setlistSelection[name], savedAt: Date())
                    try senc.encode(file).write(to: Self.setlistURL(name), options: .atomic)
                }
                dirtySetlists.removeAll()
            }
        } catch {
            append(.sys, "Save failed: \(error.localizedDescription)")
        }
    }

    func revealDataFolder() {
        saveNow()
        NSWorkspace.shared.activateFileViewerSelecting([Self.presetsURL])
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
