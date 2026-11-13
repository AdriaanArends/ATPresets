import Foundation
import Network

/// Talks to the UA Mixer Engine (the "UA Mixer Helper" process behind UAD Console) on
/// TCP 127.0.0.1:4710. Undocumented by UA, but used by ConsoleLink. Wire format:
///   request:  "<verb> <path>[?query] [value]\0"   (verbs: get, set, subscribe, unsubscribe)
///   response: JSON text terminated by "\0", e.g. {"path": "...", "data": ...}
/// Auto-Tune's in-plugin Bypass button is exposed as an ordinary plug-in parameter named "Bypass":
///   /devices/D/inputs/I/effects/E/parameters/P/NormalizedValue/value   (0.0 = off, 1.0 = on)
@MainActor
final class UAConsoleClient {
    enum State: Equatable { case connecting, connected, offline }

    struct Instance: Identifiable, Hashable {
        let effectPath: String      // /devices/0/inputs/0/effects/0
        let bypassPath: String      // .../parameters/19/NormalizedValue/value
        let deviceName: String
        let channelName: String
        let slot: Int
        let deviceOnline: Bool
        var id: String { effectPath }
        var label: String { "\(deviceName) · \(channelName) · Insert \(slot + 1)" }
    }

    static let port: NWEndpoint.Port = 4710

    var onState: ((State) -> Void)?
    var onInstances: (([Instance]) -> Void)?
    var onBypass: ((_ bypassPath: String, _ on: Bool) -> Void)?
    var onLog: ((String) -> Void)?

    private(set) var state: State = .offline
    private var conn: NWConnection?
    private var buffer = Data()
    private var subscribed = Set<String>()
    private var retry: DispatchWorkItem?
    private let queue = DispatchQueue(label: "ATPresets.UAConsole")

    func start() { connect() }

    private func connect() {
        retry?.cancel(); retry = nil
        conn?.cancel()
        buffer.removeAll()
        subscribed.removeAll()
        setState(.connecting)
        let c = NWConnection(host: "127.0.0.1", port: Self.port, using: .tcp)
        conn = c
        c.stateUpdateHandler = { [weak self] st in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(st, on: c) } }
        }
        c.start(queue: queue)
    }

    private func handle(_ st: NWConnection.State, on c: NWConnection) {
        guard c === conn else { return }
        switch st {
        case .ready:
            setState(.connected)
            onLog?("Connected to UAD Console mixer engine (127.0.0.1:\(Self.port))")
            receive(on: c)
            discover()
        case .waiting, .failed:
            // Console / UA Mixer Engine not running (connection refused) — retry quietly.
            dropAndRetry()
        case .cancelled, .setup, .preparing:
            break
        @unknown default:
            break
        }
    }

    private func dropAndRetry() {
        if state == .connected { onLog?("Lost connection to UAD Console mixer engine") }
        conn?.cancel(); conn = nil
        setState(.offline)
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.connect() } }
        retry = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: w)
    }

    private func setState(_ s: State) {
        guard s != state else { return }
        state = s
        onState?(s)
    }

    private func receive(on c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, c === self.conn else { return }
                    if let data { self.ingest(data) }
                    if complete || error != nil { self.dropAndRetry() } else { self.receive(on: c) }
                }
            }
        }
    }

    // MARK: Commands

    private func send(_ cmd: String) {
        guard state == .connected, let c = conn else { return }
        var d = Data(cmd.utf8); d.append(0)
        c.send(content: d, completion: .contentProcessed { _ in })
    }

    /// One recursive, property-filtered query returns every plug-in in the session (~40 ms).
    func discover() {
        send("get /devices?recursive=1&propfilter=EffectName,Name,DeviceName,DeviceOnline")
    }

    func setBypass(_ inst: Instance, _ on: Bool) {
        send("set \(inst.bypassPath) \(on ? "1.0" : "0.0")")
    }

    /// Reads the current Bypass value; the reply arrives through onBypass like any update.
    func refreshBypass(_ inst: Instance) {
        send("get \(inst.bypassPath)")
    }

    /// Keep subscriptions equal to the given targets (so in-plugin clicks update our UI).
    func watch(_ targets: [Instance]) {
        let want = Set(targets.map(\.bypassPath))
        for p in want.subtracting(subscribed) { send("subscribe \(p)") }
        for p in subscribed.subtracting(want) { send("unsubscribe \(p)") }
        subscribed = want
    }

    // MARK: Parsing

    private func ingest(_ data: Data) {
        buffer.append(data)
        while let z = buffer.firstIndex(of: 0) {
            let msg = buffer[buffer.startIndex..<z]
            buffer.removeSubrange(buffer.startIndex...z)
            guard !msg.isEmpty,
                  let obj = try? JSONSerialization.jsonObject(with: msg) as? [String: Any],
                  let path = obj["path"] as? String else { continue }
            if path == "/devices", let tree = obj["data"] as? [String: Any] {
                onInstances?(Self.findAutoTunes(tree))
            } else if path.hasSuffix("/NormalizedValue/value"), let n = obj["data"] as? NSNumber {
                onBypass?(path, n.doubleValue >= 0.5)
            }
        }
    }

    private static func children(_ n: [String: Any]?) -> [String: [String: Any]] {
        (n?["children"] as? [String: [String: Any]]) ?? [:]
    }

    private static func prop(_ n: [String: Any]?, _ key: String) -> Any? {
        ((n?["properties"] as? [String: Any])?[key] as? [String: Any])?["value"]
    }

    private static func sortedKeys(_ d: [String: Any]) -> [String] {
        d.keys.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
    }

    static func findAutoTunes(_ devicesNode: [String: Any]) -> [Instance] {
        var out: [Instance] = []
        let devices = children(devicesNode)
        for d in sortedKeys(devices) {
            let dev = devices[d]
            let devName = prop(dev, "DeviceName") as? String ?? "Device \(d)"
            let online = (prop(dev, "DeviceOnline") as? NSNumber)?.boolValue ?? true
            for group in ["inputs", "auxs"] {
                let chans = children(children(dev)[group])
                for ch in sortedKeys(chans) {
                    let chan = chans[ch]
                    let chName = prop(chan, "Name") as? String ?? "\(group) \(ch)"
                    let fx = children(children(chan)["effects"])
                    for e in sortedKeys(fx) {
                        let eff = fx[e]
                        guard let name = prop(eff, "EffectName") as? String,
                              name.localizedCaseInsensitiveContains("Auto-Tune") else { continue }
                        let params = children(children(eff)["parameters"])
                        guard let p = params.first(where: { (prop($0.value, "Name") as? String) == "Bypass" })?.key else { continue }
                        let ep = "/devices/\(d)/\(group)/\(ch)/effects/\(e)"
                        out.append(Instance(effectPath: ep,
                                            bypassPath: "\(ep)/parameters/\(p)/NormalizedValue/value",
                                            deviceName: devName, channelName: chName,
                                            slot: Int(e) ?? 0, deviceOnline: online))
                    }
                }
            }
        }
        return out
    }
}
