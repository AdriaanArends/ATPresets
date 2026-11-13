import AppKit
import CoreMIDI
import Foundation
import Observation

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
    var presets: [Preset] = []
    private(set) var selectedID: UUID?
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
    @ObservationIgnored private var lastFullSend = Date.distantPast
    @ObservationIgnored private var saveWork: DispatchWorkItem?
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
        // Defer MIDI setup until after the first frame so the window appears instantly.
        DispatchQueue.main.async { [weak self] in
            self?.startMIDI()
            self?.startConsole()
        }
        if let out = ProcessInfo.processInfo.environment["ATPRESETS_SNAPSHOT"] { scheduleSnapshot(to: out) }
    }

    // MARK: - Derived

    var selectedIndex: Int? { presets.firstIndex { $0.id == selectedID } }
    var selectedPreset: Preset? { selectedIndex.map { presets[$0] } }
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
        scheduleSave()
    }

    // MARK: - Sending

    private func send(_ m: MIDIMsg, label: String) {
        guard let out = output else {
            append(.sys, "No output — dropped \(m.summary)  \(label)")
            return
        }
        let s = engine.send(m, to: out.ref)
        append(.out, "\(m.summary)  [\(m.hex)]  \(label)" + (s == noErr ? "" : "  ⚠︎ err \(s)"))
    }

    private func sendParam(_ def: ParamDef, _ value: Double, force: Bool) {
        guard def.enabled else { return }
        let mv = def.midiValue(for: value)
        if !force, lastSent[def.id] == mv { return }   // de-dupe slider drags
        lastSent[def.id] = mv
        send(.cc(def.cc, mv, channel: def.channel), label: "\(def.name) = \(def.display(value))")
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
        guard let p = selectedPreset else { return }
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

    func sendRaw(cc: Int, value: Int, channel: Int) {
        send(.cc(cc, UInt8(clamping: value), channel: channel), label: "Test")
    }

    // MARK: - Presets

    func select(_ id: UUID?) {
        guard let id, id != selectedID else { return }   // never deselect; only deleteSelected() clears
        selectedID = id
        if isLive, let p = selectedPreset { sendPreset(p) }
        scheduleSave()
    }

    func next() {
        guard !presets.isEmpty else { return }
        let i = selectedIndex.map { min($0 + 1, presets.count - 1) } ?? 0
        select(presets[i].id)
    }

    func previous() {
        guard !presets.isEmpty else { return }
        let i = selectedIndex.map { max($0 - 1, 0) } ?? 0
        select(presets[i].id)
    }

    func first() { if let p = presets.first { select(p.id) } }

    func addPreset() {
        let p = Preset.fromDefaults("Preset \(presets.count + 1)", params: config.params)
        let at = selectedIndex.map { $0 + 1 } ?? presets.count
        presets.insert(p, at: at)
        select(p.id)
    }

    func duplicatePreset() {
        guard let i = selectedIndex else { return }
        var p = presets[i]
        p.id = UUID()
        p.name = Preset.clampName(String(p.name.prefix(Preset.maxNameLength - 5)) + " copy")
        presets.insert(p, at: i + 1)
        select(p.id)
    }

    func deleteSelected() {
        guard let i = selectedIndex else { return }
        presets.remove(at: i)
        selectedID = nil
        if !presets.isEmpty { select(presets[min(i, presets.count - 1)].id) }
        scheduleSave()
    }

    func movePresets(from: IndexSet, to: Int) {
        presets.move(fromOffsets: from, toOffset: to)
        scheduleSave()
    }

    func updateSelected(_ change: (inout Preset) -> Void) {
        guard let i = selectedIndex else { return }
        change(&presets[i])
        scheduleSave()
    }

    func value(_ def: ParamDef) -> Double {
        selectedPreset?.values[def.id] ?? def.defaultValue
    }

    func setValue(_ def: ParamDef, _ v: Double) {
        guard let i = selectedIndex else { return }
        let c = def.clamp(v)
        presets[i].values[def.id] = c
        if isLive { sendParam(def, c, force: false) }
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

    var bypassStatus: BypassStatus {
        let t = bypassTargets
        guard consoleState == .connected, !t.isEmpty else { return .unavailable }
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
        guard consoleState == .connected, !bypassTargets.isEmpty else {
            append(.uac, consoleState == .connected ? "Bypass: no Auto-Tune target selected" : "Bypass: UAD Console not reachable")
            return
        }
        setBypass(on)
    }

    func toggleBypass() {
        let t = bypassTargets
        guard consoleState == .connected, !t.isEmpty else {
            append(.uac, consoleState == .connected ? "Bypass: no Auto-Tune target selected" : "Bypass: UAD Console not reachable")
            return
        }
        setBypass(bypassStatus != .bypassed)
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
        if let d = try? Data(contentsOf: Self.configURL), let c = try? dec.decode(AppConfig.self, from: d) {
            config = c
        }
        config.mode = .preset   // always start in PRESET mode (editing, nothing sent)
        if let d = try? Data(contentsOf: Self.presetsURL), let lib = try? dec.decode(PresetLibrary.self, from: d) {
            presets = lib.presets.map { var p = $0; p.name = Preset.clampName(p.name); p.notes = Preset.clampNotes(p.notes); return p }
            selectedID = lib.selectedID
        } else {
            var natural = Preset.fromDefaults("Natural", params: config.params)
            natural.values["retuneSpeed"] = 40; natural.values["humanize"] = 30; natural.values["flexTune"] = 20
            natural.notes = "Transparent correction for ballads."
            var hard = Preset.fromDefaults("Hard Tune", params: config.params)
            hard.values["retuneSpeed"] = 0; hard.values["humanize"] = 0; hard.values["flexTune"] = 0
            hard.notes = "Classic robotic effect."
            presets = [natural, hard]
            selectedID = natural.id
        }
        if selectedIndex == nil { selectedID = presets.first?.id }
        // What the current setlist looked like when last saved (for the unsaved-changes dot).
        if let name = config.currentSetlist, let file = readSetlist(name) {
            savedSnapshot = file.presets.map(Self.sanitized)
        } else {
            config.currentSetlist = nil
            savedSnapshot = []
        }
        refreshSetlists()
    }

    private static func sanitized(_ p: Preset) -> Preset {
        var p = p; p.name = Preset.clampName(p.name); p.notes = Preset.clampNotes(p.notes); return p
    }

    // MARK: - Setlists

    static var setlistsDir: URL { dir.appendingPathComponent("Setlists", isDirectory: true) }

    private(set) var savedSetlists: [String] = []
    private(set) var savedSnapshot: [Preset] = []

    var currentSetlist: String? { config.currentSetlist }
    var setlistTitle: String { config.currentSetlist ?? "Untitled setlist" }
    /// Unsaved changes = presets differ from the saved file (selection doesn't count).
    var setlistDirty: Bool { presets != savedSnapshot }

    private static func setlistURL(_ name: String) -> URL {
        setlistsDir.appendingPathComponent(name + ".json")
    }

    func setlistExists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: Self.setlistURL(name).path)
    }

    func refreshSetlists() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.setlistsDir, includingPropertiesForKeys: nil)) ?? []
        savedSetlists = files.filter { $0.pathExtension == "json" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private func readSetlist(_ name: String) -> SetlistFile? {
        guard let d = try? Data(contentsOf: Self.setlistURL(name)) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(SetlistFile.self, from: d)
    }

    /// Saves the working preset list under `name` (overwrites) and makes it the current setlist.
    @discardableResult
    func saveSetlist(as rawName: String) -> Bool {
        guard let name = SetlistFile.sanitizeName(rawName) else { return false }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: Self.setlistsDir, withIntermediateDirectories: true)
            let file = SetlistFile(name: name, presets: presets, selectedID: selectedID, savedAt: Date())
            try enc.encode(file).write(to: Self.setlistURL(name), options: .atomic)
        } catch {
            append(.sys, "Saving setlist “\(name)” failed: \(error.localizedDescription)")
            return false
        }
        config.currentSetlist = name
        savedSnapshot = presets
        refreshSetlists()
        append(.sys, "Saved setlist “\(name)” (\(presets.count) presets)")
        scheduleSave()
        return true
    }

    /// Replaces the working list with a saved setlist. Never sends MIDI by itself.
    @discardableResult
    func openSetlist(_ name: String) -> Bool {
        guard let file = readSetlist(name) else {
            append(.sys, "Could not open setlist “\(name)”")
            refreshSetlists()
            return false
        }
        presets = file.presets.map(Self.sanitized)
        selectedID = file.selectedID.flatMap { id in presets.contains { $0.id == id } ? id : nil } ?? presets.first?.id
        savedSnapshot = presets
        config.currentSetlist = name
        lastSent.removeAll()
        append(.sys, "Opened setlist “\(name)” (\(presets.count) presets)")
        scheduleSave()
        return true
    }

    /// Starts a blank, untitled setlist.
    func newSetlist() {
        presets = []; selectedID = nil
        savedSnapshot = []
        config.currentSetlist = nil
        lastSent.removeAll()
        append(.sys, "New blank setlist")
        scheduleSave()
    }

    /// Removes every preset from the current setlist (the saved file is untouched until you Save).
    func clearSetlist() {
        let n = presets.count
        presets = []; selectedID = nil
        append(.sys, "Cleared \(n) presets from “\(setlistTitle)”")
        scheduleSave()
    }

    func deleteSavedSetlist(_ name: String) {
        try? FileManager.default.removeItem(at: Self.setlistURL(name))
        if config.currentSetlist == name {
            config.currentSetlist = nil
            savedSnapshot = []
        }
        refreshSetlists()
        append(.sys, "Deleted saved setlist “\(name)”")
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
            try enc.encode(PresetLibrary(presets: presets, selectedID: selectedID)).write(to: Self.presetsURL, options: .atomic)
            try enc.encode(config).write(to: Self.configURL, options: .atomic)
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
