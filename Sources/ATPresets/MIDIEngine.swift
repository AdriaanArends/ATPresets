import CoreMIDI
import Foundation

struct MIDIEndpointInfo: Identifiable, Hashable {
    let ref: MIDIEndpointRef
    let uniqueID: Int32
    let name: String
    let isIAC: Bool
    /// IAC bus N's source and destination share one entity — used to find the output bus's echo.
    let entity: MIDIEntityRef
    var id: Int32 { uniqueID }
}

/// Thin CoreMIDI wrapper: one output port (sends to a chosen destination, e.g. an IAC bus),
/// one input port connected to every source (controllers + IAC buses for echo monitoring),
/// and setup-change notifications for hot-plugging.
final class MIDIEngine {
    private var client = MIDIClientRef()
    private var outPort = MIDIPortRef()
    private var inPort = MIDIPortRef()
    private var connected = Set<MIDIEndpointRef>()

    /// Called on the main queue.
    var onSetupChanged: (() -> Void)?
    /// Called on the main queue with the source endpoint and a batch of channel-voice messages.
    var onReceive: ((MIDIEndpointRef, [MIDIMsg]) -> Void)?

    func start() -> OSStatus {
        var s = MIDIClientCreateWithBlock("ATPresets" as CFString, &client) { [weak self] note in
            guard note.pointee.messageID == .msgSetupChanged else { return }
            DispatchQueue.main.async { self?.onSetupChanged?() }
        }
        guard s == noErr else { return s }
        s = MIDIOutputPortCreate(client, "ATPresets Out" as CFString, &outPort)
        guard s == noErr else { return s }
        s = MIDIInputPortCreateWithProtocol(client, "ATPresets In" as CFString, ._1_0, &inPort) { [weak self] list, refCon in
            let src = MIDIEndpointRef(UInt32(truncatingIfNeeded: UInt(bitPattern: refCon)))
            let msgs = MIDIEngine.parse(list)
            guard !msgs.isEmpty else { return }
            DispatchQueue.main.async { self?.onReceive?(src, msgs) }
        }
        return s
    }

    /// Extracts MIDI 1.0 channel-voice messages (UMP type 2); skips clock/sysex/etc.
    static func parse(_ list: UnsafePointer<MIDIEventList>) -> [MIDIMsg] {
        var out: [MIDIMsg] = []
        let wordsOffset = MemoryLayout<MIDIEventPacket>.offset(of: \MIDIEventPacket.words)!
        for pkt in list.unsafeSequence() {
            let count = Int(pkt.pointee.wordCount)
            let words = UnsafeRawPointer(pkt).advanced(by: wordsOffset).assumingMemoryBound(to: UInt32.self)
            var i = 0
            while i < count {
                let w = words[i]
                let mt = w >> 28
                if mt == 0x2 {
                    out.append(MIDIMsg(status: UInt8((w >> 16) & 0xFF), d1: UInt8((w >> 8) & 0x7F), d2: UInt8(w & 0x7F)))
                }
                i += umpWordCount(mt)
            }
        }
        return out
    }

    private static func umpWordCount(_ mt: UInt32) -> Int {
        switch mt {
        case 0x0, 0x1, 0x2, 0x6, 0x7: return 1
        case 0x3, 0x4, 0x8, 0x9, 0xA: return 2
        case 0xB, 0xC: return 3
        default: return 4
        }
    }

    @discardableResult
    func send(_ m: MIDIMsg, to dest: MIDIEndpointRef) -> OSStatus {
        var list = MIDIEventList()
        var word: UInt32 = 0x2000_0000 | UInt32(m.status) << 16 | UInt32(m.d1) << 8 | UInt32(m.d2)
        return withUnsafeMutablePointer(to: &list) { lp in
            let pkt = MIDIEventListInit(lp, ._1_0)
            _ = MIDIEventListAdd(lp, MemoryLayout<MIDIEventList>.size, pkt, 0, 1, &word)
            return MIDISendEventList(outPort, dest, lp)
        }
    }

    // MARK: Endpoints

    func destinations() -> [MIDIEndpointInfo] {
        (0..<MIDIGetNumberOfDestinations()).compactMap { info(MIDIGetDestination($0)) }
    }

    func sources() -> [MIDIEndpointInfo] {
        (0..<MIDIGetNumberOfSources()).compactMap { info(MIDIGetSource($0)) }
    }

    /// Connect newly appeared sources, drop vanished ones.
    func syncSources(_ list: [MIDIEndpointInfo]) {
        let current = Set(list.map(\.ref))
        for src in current.subtracting(connected) {
            MIDIPortConnectSource(inPort, src, UnsafeMutableRawPointer(bitPattern: UInt(src)))
        }
        for src in connected.subtracting(current) {
            MIDIPortDisconnectSource(inPort, src)
        }
        connected = current
    }

    private func info(_ ref: MIDIEndpointRef) -> MIDIEndpointInfo? {
        guard ref != 0 else { return nil }
        var offline: Int32 = 0
        MIDIObjectGetIntegerProperty(ref, kMIDIPropertyOffline, &offline)
        if offline != 0 { return nil }
        var uid: Int32 = 0
        MIDIObjectGetIntegerProperty(ref, kMIDIPropertyUniqueID, &uid)
        let name = Self.string(ref, kMIDIPropertyDisplayName) ?? Self.string(ref, kMIDIPropertyName) ?? "Unknown"
        var entity = MIDIEntityRef()
        if MIDIEndpointGetEntity(ref, &entity) != noErr { entity = 0 }
        return MIDIEndpointInfo(ref: ref, uniqueID: uid, name: name, isIAC: Self.isIAC(ref), entity: entity)
    }

    private static func isIAC(_ ref: MIDIEndpointRef) -> Bool {
        var entity = MIDIEntityRef()
        guard MIDIEndpointGetEntity(ref, &entity) == noErr, entity != 0 else { return false }
        var device = MIDIDeviceRef()
        guard MIDIEntityGetDevice(entity, &device) == noErr, device != 0 else { return false }
        let owner = string(device, kMIDIPropertyDriverOwner) ?? ""
        let name = string(device, kMIDIPropertyName) ?? ""
        return owner.contains("IAC") || name == "IAC Driver"
    }

    private static func string(_ obj: MIDIObjectRef, _ prop: CFString) -> String? {
        var cf: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(obj, prop, &cf) == noErr, let s = cf?.takeRetainedValue() else { return nil }
        return s as String
    }
}
