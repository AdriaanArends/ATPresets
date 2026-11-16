import AppKit
import SwiftUI
import CoreMIDI
import Foundation

/// `ATPresets --selftest` : checks value mapping and, if an IAC bus is online,
/// sends a CC to it and verifies it comes back on the bus's source (loopback).
enum SelfTest {
    static func run() -> Never {
        var failures = 0
        func check(_ cond: Bool, _ msg: String) {
            print(cond ? "  ok   \(msg)" : "  FAIL \(msg)")
            if !cond { failures += 1 }
        }

        print("Value mapping")
        let d = Dictionary(uniqueKeysWithValues: ParamDef.autoTuneDefaults.map { ($0.id, $0) })
        check(d["retuneSpeed"]!.midiValue(for: 0) == 0, "retune 0ms -> 0")
        check(d["retuneSpeed"]!.midiValue(for: 400) == 127, "retune 400ms -> 127")
        check(d["retuneSpeed"]!.midiValue(for: 999) == 127, "retune clamps above max")
        check(d["naturalVibrato"]!.midiValue(for: 0) == 64, "vibrato 0dB -> 64 (centre)")
        check(d["naturalVibrato"]!.midiValue(for: -12) == 0, "vibrato -12dB -> 0")
        check(d["key"]!.midiValue(for: 0) == 0 && d["key"]!.midiValue(for: 11) == 127, "key C->0, B->127")
        check(d["scale"]!.midiValue(for: 0) == 0 && d["scale"]!.midiValue(for: 1) == 5 && d["scale"]!.midiValue(for: 2) == 10, "scale Major 0, Minor 5, Chromatic 10")
        check(d["key"]!.midiValue(for: 1) == 13 && d["key"]!.midiValue(for: 10) == 126, "key C# -> 13, Bb -> 126")
        check(d["vibShape"]!.midiValue(for: 2) == 85, "vibrato shape index 2 of 4 -> 85")
        let onOff = ParamDef(id: "t", name: "T", kind: .toggle, max: 1, cc: 1)
        check(onOff.midiValue(for: 1) == 127 && onOff.midiValue(for: 0) == 0, "toggle 0/127")
        var custom = d["vibShape"]!; custom.optionValues = [0, 10, 20]
        check(custom.midiValue(for: 2) == 20, "explicit optionValues override")
        let trig = MIDITrigger(MIDIMsg.cc(64, 127, channel: 3))
        check(trig?.kind == .cc && trig?.channel == 3 && trig?.number == 64, "CC press -> trigger")
        check(MIDITrigger(MIDIMsg(status: 0x82, d1: 60, d2: 0)) == nil, "Note Off not learnable")
        check(MIDITrigger(MIDIMsg.cc(64, 0, channel: 3)) != nil, "CC 0 learnable (toggle buttons may start off)")
        check(MIDITrigger.event(MIDIMsg.cc(64, 0, channel: 3))?.on == false, "CC 0 = off event")
        check(MIDITrigger.event(MIDIMsg(status: 0x92, d1: 60, d2: 0))?.on == false, "Note On vel 0 = off event")
        check(MIDITrigger.event(MIDIMsg(status: 0x92, d1: 60, d2: 90))?.on == true, "Note On = on event")

        print("Input limits")
        check(IntField.sanitize("12a3", maxDigits: 3) == "123", "letters stripped from CC field")
        check(IntField.sanitize("1278", maxDigits: 3) == "127", "CC field capped at 3 characters")
        check(IntField.sanitize("-5 ٣.2", maxDigits: 3) == "52", "signs, spaces, non-ASCII digits rejected")
        check(IntField.sanitize("123", maxDigits: 2) == "12", "channel field capped at 2 characters")
        check(Preset.clampName(String(repeating: "x", count: 500)).count == Preset.maxNameLength, "preset name capped at \(Preset.maxNameLength)")
        check(Preset.clampName("Natural") == "Natural", "short name unchanged")
        check(Preset.clampNotes(String(repeating: "n", count: 2000)).count == 350, "notes capped at 350")
        check(Preset.clampNotes("é🎤 notes") == "é🎤 notes", "short notes (incl. emoji) unchanged")

        MainActor.assumeIsolated {
            var bound = String(repeating: "a", count: 345)
            let editor = LimitedTextEditor(text: Binding(get: { bound }, set: { bound = $0 }), limit: 350)
            let coord = editor.makeCoordinator()
            let tv = NSTextView(frame: .init(x: 0, y: 0, width: 200, height: 100))
            tv.string = bound
            tv.delegate = coord
            tv.setSelectedRange(NSRange(location: 345, length: 0))
            tv.insertText("0123456789ABCDEFGHIJ", replacementRange: NSRange(location: 345, length: 0))   // paste 20
            check(tv.string.count == 350 && tv.string.hasSuffix("01234"), "paste over limit cut to fit (350)")
            check(bound.count == 350, "binding receives 350 chars")
            tv.insertText("x", replacementRange: tv.selectedRange())
            check(tv.string.count == 350, "typing at limit rejected")
            tv.insertText("Z", replacementRange: NSRange(location: 0, length: 3))                      // replace 3 with 1
            check(tv.string.count == 348 && tv.string.hasPrefix("Z"), "replacing a selection still allowed")
        }

        print("MIDI")
        let engine = MIDIEngine()
        var received: [MIDIMsg] = []
        engine.onReceive = { _, m in received += m }
        let s = engine.start()
        check(s == noErr, "CoreMIDI client started (status \(s))")
        let dests = engine.destinations(), srcs = engine.sources()
        print("  destinations: \(dests.map { $0.name + ($0.isIAC ? " [IAC]" : "") })")
        print("  sources:      \(srcs.map { $0.name + ($0.isIAC ? " [IAC]" : "") })")
        if let iac = dests.first(where: \.isIAC) {
            engine.syncSources(srcs.filter { $0.isIAC && $0.name == iac.name })
            let probe = MIDIMsg.cc(119, 42, channel: 16)
            check(engine.send(probe, to: iac.ref) == noErr, "sent \(probe.summary) to \(iac.name)")
            let deadline = Date().addingTimeInterval(1.0)
            while !received.contains(probe) && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            check(received.contains(probe), "loopback received on \(iac.name)")
        } else {
            print("  skip loopback — no IAC bus online")
        }
        print("UAD Console link")
        MainActor.assumeIsolated {
            func spin(until cond: () -> Bool, _ secs: Double) {
                let end = Date().addingTimeInterval(secs)
                while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            }
            let ua = UAConsoleClient()
            var found: [UAConsoleClient.Instance]? = nil
            var states: [String: Bool] = [:]
            ua.onInstances = { found = $0 }
            ua.onBypass = { states[$0] = $1 }
            ua.start()
            spin(until: { found != nil || ua.state == .offline }, 3)
            guard let list = found else { print("  skip — UAD Console mixer engine not reachable"); return }
            check(true, "connected, found \(list.count) Auto-Tune instance(s)")
            for i in list { print("    \(i.label)\(i.deviceOnline ? "" : " (offline)")  \(i.bypassPath)") }
            guard CommandLine.arguments.contains("--bypass"), let t = list.first else { return }
            ua.watch([t])
            spin(until: { states[t.bypassPath] != nil }, 2)
            guard let original = states[t.bypassPath] else { check(false, "read bypass state"); return }
            ua.setBypass(t, !original)
            spin(until: { states[t.bypassPath] == !original }, 2)
            check(states[t.bypassPath] == !original, "bypass flipped to \(!original ? "On" : "Off") on \(t.label)")
            ua.setBypass(t, original)
            spin(until: { states[t.bypassPath] == original }, 2)
            check(states[t.bypassPath] == original, "bypass restored to \(original ? "On" : "Off")")
        }
        print("Setlists")
        if ProcessInfo.processInfo.environment["ATPRESETS_DATA_DIR"] == nil {
            print("  skip — set ATPRESETS_DATA_DIR to a scratch folder to run (keeps your real data untouched)")
        } else {
            MainActor.assumeIsolated {
                check(SetlistFile.sanitizeName("  ../a/b:c  ") == "-a-b-c", "setlist name sanitized for file system")
                check(SetlistFile.sanitizeName("   ") == nil, "blank setlist name rejected")
                let m = AppModel()
                m.newSetlist()
                check(m.presets.isEmpty && !m.setlistDirty && m.currentSetlist == nil, "new blank setlist is empty & clean")
                m.addPreset(); m.addPreset()
                m.updateSelected { $0.name = "Luna hard" }
                check(m.setlistDirty, "adding presets marks setlist dirty")
                check(m.saveSetlist(as: "LUNA") && !m.setlistDirty && m.currentSetlist == "LUNA", "save as LUNA")
                m.newSetlist(); m.addPreset()
                m.updateSelected { $0.name = "Jasper soft" }
                check(m.saveSetlist(as: "JASPER"), "save as JASPER")
                check(m.savedSetlists == ["JASPER", "LUNA"], "both setlists listed")
                check(m.openSetlist("LUNA") && m.presets.count == 2 && m.presets.contains { $0.name == "Luna hard" }, "open LUNA restores its 2 presets")
                check(m.selectedPreset?.name == "Luna hard", "open restores the selected preset")
                check(!m.setlistDirty, "freshly opened setlist is clean")
                m.updateSelected { $0.notes = "changed" }
                check(m.setlistDirty, "editing makes it dirty")
                check(m.openSetlist("LUNA") && m.selectedPreset?.notes != "changed", "re-open = revert to saved")
                m.clearSetlist()
                check(m.presets.isEmpty && m.setlistDirty && m.currentSetlist == "LUNA", "clear empties list, keeps name, dirty")
                check(m.openSetlist("JASPER") && m.presets.first?.name == "Jasper soft", "switch to JASPER")
                check(m.openSetlist("LUNA") && m.presets.count == 2, "LUNA file untouched by clear-without-save")
                m.deleteSavedSetlist("JASPER")
                check(m.savedSetlists == ["LUNA"], "delete removes saved setlist")
            }
        }
        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILURE(S)")
        exit(failures == 0 ? 0 : 1)
    }
}
