import Foundation
import Testing
@testable import ATPresets

// MARK: - Builders for mixer-engine JSON trees ({"properties": {K: {"value": V}}, "children": {…}})

struct Ch {
    var name: String
    var active = true
    var hidden = false
    var stereo = false
    var fx: [String] = []
}

private func node(_ props: [String: Any], _ children: [String: Any] = [:]) -> [String: Any] {
    ["properties": props.mapValues { ["value": $0] }, "children": children]
}

private func effect(_ name: String) -> [String: Any] {
    let params: [String: Any] = Dictionary(uniqueKeysWithValues: (0..<20).map { i in
        ("\(i)", node(["Name": i == 19 ? "Bypass" : "Param \(i)"]))
    })
    return node(["EffectName": name], ["parameters": ["children": params]])
}

private func channel(_ c: Ch) -> [String: Any] {
    let fx = Dictionary(uniqueKeysWithValues: c.fx.enumerated().map { ("\($0.offset)", effect($0.element)) })
    return node(["Name": c.name, "Active": c.active, "ChannelHidden": c.hidden, "Stereo": c.stereo],
                ["effects": ["children": fx]])
}

func devicesTree(_ devices: [(name: String, online: Bool, inputs: [Ch], auxs: [Ch])]) -> [String: Any] {
    var out: [String: Any] = [:]
    for (i, d) in devices.enumerated() {
        let ins = Dictionary(uniqueKeysWithValues: d.inputs.enumerated().map { ("\($0.offset)", channel($0.element)) })
        let aux = Dictionary(uniqueKeysWithValues: d.auxs.enumerated().map { ("\($0.offset)", node(["Name": $0.element.name],
            ["effects": ["children": Dictionary(uniqueKeysWithValues: $0.element.fx.enumerated().map { ("\($0.offset)", effect($0.element)) })]])) })
        out["\(i)"] = node(["DeviceName": d.name, "DeviceOnline": d.online],
                           ["inputs": ["children": ins], "auxs": ["children": aux]])
    }
    return ["children": out]
}

let AT = "UAD Auto-Tune Realtime Advanced"

/// Shaped like the real session on the user's Mac (2026-11-13).
let realSession = devicesTree([
    ("Apollo Twin X Gen 2", false, [
        Ch(name: "ANALOG 1", fx: [AT, "UAD Teletronix LA-2A Legacy"]), Ch(name: "ANALOG 2", fx: [AT]),
        Ch(name: "ADAT 1", active: false),
        Ch(name: "S/PDIF L", stereo: true), Ch(name: "S/PDIF R", active: false, stereo: true),
        Ch(name: "VIRTUAL 1", stereo: true), Ch(name: "VIRTUAL 2", active: false, stereo: true),
        Ch(name: "TALKBACK", active: false),
    ], [Ch(name: "AUX 1"), Ch(name: "AUX 2")]),
    ("Apollo x4", false, [
        Ch(name: "ANALOG 1", fx: [AT, "UAD bx_saturator V2"]), Ch(name: "ANALOG 2"), Ch(name: "ANALOG 3"), Ch(name: "ANALOG 4"),
        Ch(name: "S/PDIF L", stereo: true), Ch(name: "S/PDIF R", active: false, stereo: true),
        Ch(name: "VIRTUAL 1", stereo: true), Ch(name: "VIRTUAL 2", active: false, stereo: true),
        Ch(name: "VIRTUAL 3"), Ch(name: "VIRTUAL 4"),
    ], [Ch(name: "AUX 1"), Ch(name: "AUX 2")]),
    ("Apollo Twin MkII", false, [
        Ch(name: "ANALOG 1"), Ch(name: "ANALOG 2"),
        Ch(name: "S/PDIF L", stereo: true), Ch(name: "S/PDIF R", active: false, stereo: true),
        Ch(name: "VIRTUAL 1"), Ch(name: "VIRTUAL 2"),
    ], [Ch(name: "AUX 1"), Ch(name: "AUX 2")]),
    ("Arrow", false, [
        Ch(name: "LUNA", fx: [AT]), Ch(name: "ANALOG 2", fx: [AT]), Ch(name: "VIRTUAL 1"), Ch(name: "VIRTUAL 2"),
        Ch(name: "VIRTUAL 5", active: false),
    ], [Ch(name: "AUX 1", fx: [AT]), Ch(name: "AUX 2")]),
])

@Suite("UAD Console engine data")
@MainActor
struct UAConsoleTests {
    @Test("finds every Auto-Tune insert, in device / channel / slot order, with its Bypass parameter")
    func findsAll() {
        let found = UAConsoleClient.findAutoTunes(realSession)
        #expect(found.map(\.label) == [
            "Apollo Twin X Gen 2 · ANALOG 1 · Insert 1",
            "Apollo Twin X Gen 2 · ANALOG 2 · Insert 1",
            "Apollo x4 · ANALOG 1 · Insert 1",
            "Arrow · LUNA · Insert 1",
            "Arrow · ANALOG 2 · Insert 1",
            "Arrow · AUX 1 · Insert 1",
        ])
        #expect(found[0].effectPath == "/devices/0/inputs/0/effects/0")
        #expect(found[0].bypassPath == "/devices/0/inputs/0/effects/0/parameters/19/NormalizedValue/value")
        #expect(found[5].effectPath == "/devices/3/auxs/0/effects/0")
    }

    @Test("other plug-ins and Auto-Tune without a Bypass parameter are ignored")
    func ignoresOthers() {
        var tree = devicesTree([("Dev", true, [Ch(name: "ANALOG 1", fx: ["UAD Pultec-Pro Legacy", AT])], [])])
        // Remove the Bypass parameter from a copy of the Auto-Tune effect → not a usable target.
        var dev = ((tree["children"] as! [String: Any])["0"] as! [String: Any])
        var devChildren = dev["children"] as! [String: Any]
        var inputs = devChildren["inputs"] as! [String: Any]
        var chans = inputs["children"] as! [String: Any]
        var ch = chans["0"] as! [String: Any]
        var chChildren = ch["children"] as! [String: Any]
        var fx = chChildren["effects"] as! [String: Any]
        var fxChildren = fx["children"] as! [String: Any]
        fxChildren["2"] = node(["EffectName": AT], ["parameters": ["children": ["0": node(["Name": "Retune Speed"])]]])
        fx["children"] = fxChildren; chChildren["effects"] = fx; ch["children"] = chChildren
        chans["0"] = ch; inputs["children"] = chans; devChildren["inputs"] = inputs; dev["children"] = devChildren
        tree["children"] = ["0": dev]
        let found = UAConsoleClient.findAutoTunes(tree)
        #expect(found.map(\.slot) == [1])
    }

    @Test("strip layout matches what Console shows: active, non-hidden inputs, stereo pairs merged")
    func layout() {
        let layout = UAConsoleClient.findAutoTunes(realSession)[0].stripLayout
        #expect(layout.devices == [
            ["ANALOG 1", "ANALOG 2", "S/PDIF", "VIRTUAL 1/2"],
            ["ANALOG 1", "ANALOG 2", "ANALOG 3", "ANALOG 4", "S/PDIF", "VIRTUAL 1/2", "VIRTUAL 3", "VIRTUAL 4"],
            ["ANALOG 1", "ANALOG 2", "S/PDIF", "VIRTUAL 1", "VIRTUAL 2"],
            ["LUNA", "ANALOG 2", "VIRTUAL 1", "VIRTUAL 2"],
        ])
        #expect(layout.auxNames == ["AUX 1", "AUX 2"])
    }

    @Test("hidden channels are left out of the layout")
    func hidden() {
        let tree = devicesTree([("Dev", true, [Ch(name: "ANALOG 1", hidden: true), Ch(name: "ANALOG 2", fx: [AT])], [])])
        let at = UAConsoleClient.findAutoTunes(tree)[0]
        #expect(at.stripLayout.devices == [["ANALOG 2"]])
        #expect(at.stripIndex == 0)
    }

    @Test("an active TALKBACK input has no mixer strip (it lives in Console's monitor section)")
    func talkback() {
        let tree = devicesTree([("Apollo x4", true, [Ch(name: "ANALOG 1", fx: [AT]), Ch(name: "ANALOG 2"),
                                                     Ch(name: "TALKBACK"), Ch(name: "N/A 1", active: false)], [])])
        #expect(UAConsoleClient.findAutoTunes(tree)[0].stripLayout.devices == [["ANALOG 1", "ANALOG 2"]])
    }

    @Test("each instance knows its device and strip position; aux inserts have no input index")
    func positions() {
        let found = UAConsoleClient.findAutoTunes(realSession)
        #expect(found.map(\.stripDevice) == [0, 0, 1, 3, 3, 3])
        #expect(found.map(\.stripIndex) == [0, 1, 0, 0, 1, nil])
        #expect(found.map(\.stripName) == ["ANALOG 1", "ANALOG 2", "ANALOG 1", "LUNA", "ANALOG 2", "AUX 1"])
    }

    @Test("stereo strip names", arguments: [
        ("S/PDIF L", "S/PDIF R", "S/PDIF"),
        ("VIRTUAL 1", "VIRTUAL 2", "VIRTUAL 1/2"),
        ("ADAT 3", "ADAT 4", "ADAT 3/4"),
    ])
    func stereoNames(left: String, right: String, expected: String) {
        #expect(UAConsoleClient.stereoStripName(left, right) == expected)
    }

    @Test("a stereo channel without a partner keeps its name")
    func stereoNoPartner() {
        #expect(UAConsoleClient.stereoStripName("VIRTUAL 7", nil) == "VIRTUAL 7")
        #expect(UAConsoleClient.stereoStripName("S/PDIF L", nil) == "S/PDIF")
    }

    @Test("engine replies: split on NUL, partial replies wait for the rest, bypass values reported")
    func ingest() {
        let c = UAConsoleClient()
        var found: [UAConsoleClient.Instance]?
        var bypass: [(String, Bool)] = []
        c.onInstances = { found = $0 }
        c.onBypass = { bypass.append(($0, $1)) }

        let tree = try! JSONSerialization.data(withJSONObject: ["path": "/devices", "data": realSession])
        let p = "/devices/0/inputs/0/effects/0/parameters/19/NormalizedValue/value"
        var stream = tree + Data([0])
        stream += Data(#"{"path": "\#(p)", "data": 1.0}"#.utf8) + Data([0])
        stream += Data(#"{"path": "\#(p)", "data": 0.0}"#.utf8)   // no terminator yet

        c.ingest(stream.prefix(100))          // a reply split across TCP reads
        #expect(found == nil)
        c.ingest(stream.dropFirst(100))
        #expect(found?.count == 6)
        #expect(bypass.count == 1 && bypass[0].0 == p && bypass[0].1 == true)
        c.ingest(Data([0]))                   // terminator of the last reply arrives
        #expect(bypass.count == 2 && bypass[1].1 == false)
    }

    @Test("garbage and unrelated replies are ignored without crashing")
    func ingestGarbage() {
        let c = UAConsoleClient()
        var calls = 0
        c.onInstances = { _ in calls += 1 }
        c.onBypass = { _, _ in calls += 1 }
        c.ingest(Data("not json".utf8) + Data([0]) + Data([0]) + Data(#"{"path": "/SampleRate", "data": 48000}"#.utf8) + Data([0]))
        #expect(calls == 0)
    }
}
