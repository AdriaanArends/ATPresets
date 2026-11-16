import CoreMIDI
import Testing
@testable import ATPresets

@Suite("MIDI messages")
struct MIDIMsgTests {
    @Test("CC and Program Change build the right status byte per channel")
    func constructors() {
        #expect(MIDIMsg.cc(20, 64, channel: 1) == MIDIMsg(status: 0xB0, d1: 20, d2: 64))
        #expect(MIDIMsg.cc(20, 64, channel: 16).status == 0xBF)
        #expect(MIDIMsg.program(5, channel: 3) == MIDIMsg(status: 0xC2, d1: 5, d2: 0))
        let m = MIDIMsg.cc(21, 0, channel: 10)
        #expect(m.type == 0xB0 && m.channel == 10)
    }

    @Test("out-of-range numbers are masked to 7 bits instead of corrupting the status byte")
    func masking() {
        #expect(MIDIMsg.cc(200, 255, channel: 1) == MIDIMsg(status: 0xB0, d1: 200 & 0x7F, d2: 0x7F))
    }

    @Test("hex: 2 bytes for Program Change / Channel Aftertouch, 3 otherwise")
    func hex() {
        #expect(MIDIMsg.cc(20, 64, channel: 1).hex == "B0 14 40")
        #expect(MIDIMsg.program(5, channel: 1).hex == "C0 05")
        #expect(MIDIMsg(status: 0xD0, d1: 9, d2: 0).hex == "D0 09")
    }

    @Test("monitor summaries")
    func summary() {
        #expect(MIDIMsg.cc(20, 64, channel: 1).summary == "CC        ch1  #20 = 64")
        #expect(MIDIMsg(status: 0x90, d1: 60, d2: 100).summary == "Note On   ch1  C4 vel 100")
        #expect(MIDIMsg(status: 0xE0, d1: 0, d2: 64).summary == "PitchBend ch1  0")
    }

    @Test("note names", arguments: [(UInt8(60), "C4"), (0, "C-1"), (69, "A4"), (127, "G9")])
    func noteName(n: UInt8, name: String) {
        #expect(MIDIMsg.noteName(n) == name)
    }
}

@Suite("Remote triggers (Learn & button presses)")
struct MIDITriggerTests {
    @Test("a CC press is learned as that CC on that channel")
    func learnCC() {
        let t = MIDITrigger(MIDIMsg.cc(64, 127, channel: 3))
        #expect(t == MIDITrigger(kind: .cc, channel: 3, number: 64))
    }

    @Test("CC value 0 is still learnable (latching buttons may send off first)")
    func learnCCZero() {
        #expect(MIDITrigger(MIDIMsg.cc(64, 0, channel: 3)) != nil)
    }

    @Test("Note Off and Note On velocity 0 are not learnable; Note On and Program Change are")
    func learnNotes() {
        #expect(MIDITrigger(MIDIMsg(status: 0x82, d1: 60, d2: 0)) == nil)
        #expect(MIDITrigger(MIDIMsg(status: 0x92, d1: 60, d2: 0)) == nil)
        #expect(MIDITrigger(MIDIMsg(status: 0x92, d1: 60, d2: 90)) == MIDITrigger(kind: .note, channel: 3, number: 60))
        #expect(MIDITrigger(MIDIMsg.program(7, channel: 1)) == MIDITrigger(kind: .program, channel: 1, number: 7))
    }

    @Test("on/off events: CC>0 on, CC 0 off, Note On on, Note On vel 0 / Note Off off, PC always on")
    func events() {
        #expect(MIDITrigger.event(MIDIMsg.cc(64, 1, channel: 1))?.on == true)
        #expect(MIDITrigger.event(MIDIMsg.cc(64, 0, channel: 1))?.on == false)
        #expect(MIDITrigger.event(MIDIMsg(status: 0x90, d1: 60, d2: 90))?.on == true)
        #expect(MIDITrigger.event(MIDIMsg(status: 0x90, d1: 60, d2: 0))?.on == false)
        #expect(MIDITrigger.event(MIDIMsg(status: 0x80, d1: 60, d2: 64))?.on == false)
        #expect(MIDITrigger.event(MIDIMsg.program(3, channel: 1))?.on == true)
    }

    @Test("press and release of one button map to the same trigger")
    func pressReleaseSameTrigger() {
        let press = MIDITrigger.event(MIDIMsg(status: 0x90, d1: 60, d2: 90))?.trigger
        let release = MIDITrigger.event(MIDIMsg(status: 0x80, d1: 60, d2: 0))?.trigger
        #expect(press != nil && press == release)
    }

    @Test("messages that can't be buttons are ignored", arguments: [UInt8(0xE0), 0xD0, 0xA0])
    func ignored(status: UInt8) {
        #expect(MIDITrigger.event(MIDIMsg(status: status, d1: 1, d2: 1)) == nil)
    }

    @Test("labels")
    func labels() {
        #expect(MIDITrigger(kind: .cc, channel: 2, number: 64).label == "CC 64 · ch 2")
        #expect(MIDITrigger(kind: .note, channel: 1, number: 60).label == "Note C4 · ch 1")
        #expect(MIDITrigger(kind: .program, channel: 16, number: 0).label == "PC 0 · ch 16")
    }
}

@Suite("Incoming MIDI parsing (Universal MIDI Packets)")
struct MIDIParseTests {
    private func parse(_ words: [UInt32]) -> [MIDIMsg] {
        var list = MIDIEventList()
        return withUnsafeMutablePointer(to: &list) { lp in
            let pkt = MIDIEventListInit(lp, ._1_0)
            var w = words
            _ = MIDIEventListAdd(lp, MemoryLayout<MIDIEventList>.size, pkt, 0, w.count, &w)
            return MIDIEngine.parse(UnsafePointer(lp))
        }
    }

    @Test("MIDI 1.0 channel-voice words become messages")
    func channelVoice() {
        #expect(parse([0x20B0_1440]) == [MIDIMsg(status: 0xB0, d1: 0x14, d2: 0x40)])
        #expect(parse([0x2093_3C64, 0x20C2_0500]) == [MIDIMsg(status: 0x93, d1: 60, d2: 100), MIDIMsg(status: 0xC2, d1: 5, d2: 0)])
    }

    @Test("clock, SysEx and MIDI 2.0 words are skipped without losing the messages after them")
    func skipsOtherTypes() {
        let words: [UInt32] = [
            0x10F8_0000,                // system real-time (1 word)
            0x3016_7E7F, 0x0D70_0000,   // SysEx7 (2 words)
            0x40B0_1400, 0x8000_0000,   // MIDI 2.0 CC (2 words)
            0x20B0_1540,                // MIDI 1.0 CC
        ]
        #expect(parse(words) == [MIDIMsg(status: 0xB0, d1: 0x15, d2: 0x40)])
    }

    @Test("data bytes are limited to 7 bits")
    func dataMasked() {
        #expect(parse([0x20B0_FFFF]) == [MIDIMsg(status: 0xB0, d1: 0x7F, d2: 0x7F)])
    }
}
