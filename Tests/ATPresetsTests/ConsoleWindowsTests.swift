import CoreGraphics
import Testing
@testable import ATPresets

private typealias Button = (title: String, rect: CGRect)
private typealias Opener = ConsoleWindowOpener

private let realLayout = StripLayout(devices: [
    ["ANALOG 1", "ANALOG 2", "S/PDIF", "VIRTUAL 1/2"],
    ["ANALOG 1", "ANALOG 2", "ANALOG 3", "ANALOG 4", "S/PDIF", "VIRTUAL 1/2", "VIRTUAL 3", "VIRTUAL 4"],
    ["ANALOG 1", "ANALOG 2", "S/PDIF", "VIRTUAL 1", "VIRTUAL 2"],
    ["LUNA", "ANALOG 2", "VIRTUAL 1", "VIRTUAL 2"],
], auxNames: ["AUX 1", "AUX 2"])

/// Console's mixer as Accessibility reported it on the user's Mac: strips 96 pt wide, name buttons
/// at the bottom (y 1960), four 96×48 insert slots from y 1234, plus the other controls of a strip.
private func mixer(_ names: [String], firstX: CGFloat = -1024) -> [Button] {
    var out: [Button] = []
    for (i, name) in names.enumerated() {
        let x = firstX + CGFloat(i) * 96
        out.append(("", CGRect(x: x, y: 1181, width: 96, height: 5)))           // thin bar above inserts
        for s in 0..<4 { out.append(("", CGRect(x: x, y: 1234 + CGFloat(s) * 50, width: 96, height: 48))) }
        out.append(("AUX 1", CGRect(x: x, y: 1516, width: 96, height: 35)))     // send buttons
        out.append(("S", CGRect(x: x + 13, y: 1651, width: 32, height: 19)))
        out.append(("0.0", CGRect(x: x + 50, y: 1929, width: 37, height: 16)))
        out.append((name, CGRect(x: x, y: 1960, width: 96, height: 28)))         // strip name
    }
    // The aux pane: same row and width, but off the input strips' grid.
    out.append(("AUX 1", CGRect(x: -306, y: 1960, width: 96, height: 28)))
    out.append(("AUX 2", CGRect(x: -210, y: 1960, width: 96, height: 28)))
    for s in 0..<4 { out.append(("", CGRect(x: -306, y: 1218 + CGFloat(s) * 50, width: 96, height: 48))) }
    return out
}

/// What was on screen: Twin X Gen 2's 4 strips and the first 7 of the x4.
private let realScreen = mixer(["ANALOG 1", "ANALOG 2", "S/PDIF", "VIRTUAL 1/2",
                                "ANALOG 1", "ANALOG 2", "ANALOG 3", "ANALOG 4", "S/PDIF", "VIRTUAL 1/2", "VIRTUAL 3"])

private func target(_ name: String, device: Int, index: Int?, slot: Int = 0, layout: StripLayout = realLayout) -> Opener.Target {
    Opener.Target(stripName: name, slot: slot, layout: layout, device: device, index: index)
}

@Suite("Finding the Auto-Tune strip on screen")
struct LocateStripTests {
    private let visible = ["ANALOG 1", "ANALOG 2", "S/PDIF", "VIRTUAL 1/2",
                           "ANALOG 1", "ANALOG 2", "ANALOG 3", "ANALOG 4", "S/PDIF", "VIRTUAL 1/2", "VIRTUAL 3"]

    @Test("same-named strips on two devices resolve to the right device")
    func twoDevices() {
        #expect(Opener.locateStrip(visible: visible, layout: realLayout, device: 0, index: 0) == .success(0))
        #expect(Opener.locateStrip(visible: visible, layout: realLayout, device: 1, index: 0) == .success(4))
        #expect(Opener.locateStrip(visible: visible, layout: realLayout, device: 0, index: 1) == .success(1))
    }

    @Test("scrolled: device A's ANALOG 1 is off screen, only device B's is visible")
    func scrolledLeftStripGone() {
        let shown = Array(visible.dropFirst(4))   // [ANALOG 1 (x4), ANALOG 2, …]
        // Target is the Twin X's ANALOG 1 — it is NOT on screen, so don't click the x4's.
        #expect(Opener.locateStrip(visible: shown, layout: realLayout, device: 0, index: 0) == .failure(.notVisible))
        #expect(Opener.locateStrip(visible: shown, layout: realLayout, device: 1, index: 0) == .success(0))
    }

    @Test("scrolled: earlier same-named strips off screen don't shift which strip is used")
    func scrolledCountShift() {
        // Twin X fully scrolled away; x4 partly visible, then the Twin MkII.
        let shown = ["ANALOG 3", "ANALOG 4", "S/PDIF", "VIRTUAL 1/2", "VIRTUAL 3", "VIRTUAL 4",
                     "ANALOG 1", "ANALOG 2", "S/PDIF", "VIRTUAL 1", "VIRTUAL 2"]
        #expect(Opener.locateStrip(visible: shown, layout: realLayout, device: 2, index: 0) == .success(6))
        #expect(Opener.locateStrip(visible: shown, layout: realLayout, device: 1, index: 0) == .failure(.notVisible))
    }

    @Test("only the target strip visible and two devices could own it → refuse (ambiguous)")
    func lonelyStripAmbiguous() {
        #expect(Opener.locateStrip(visible: ["ANALOG 1"], layout: realLayout, device: 0, index: 0) == .failure(.ambiguous))
    }

    @Test("identical devices next to each other can't be told apart → refuse")
    func identicalDevices() {
        let twins = StripLayout(devices: [["ANALOG 1", "ANALOG 2"], ["ANALOG 1", "ANALOG 2"]])
        let shown = ["ANALOG 1", "ANALOG 2", "ANALOG 1", "ANALOG 2"]
        #expect(Opener.locateStrip(visible: shown, layout: twins, device: 1, index: 0) == .failure(.ambiguous))
    }

    @Test("a unique name is found even with nothing around it")
    func uniqueName() {
        #expect(Opener.locateStrip(visible: ["LUNA", "ANALOG 2"], layout: realLayout, device: 3, index: 0) == .success(0))
    }

    @Test("bad indexes fail instead of crashing")
    func badIndexes() {
        #expect(Opener.locateStrip(visible: visible, layout: realLayout, device: 9, index: 0) == .failure(.notVisible))
        #expect(Opener.locateStrip(visible: visible, layout: realLayout, device: 0, index: 9) == .failure(.notVisible))
        #expect(Opener.locateStrip(visible: [], layout: realLayout, device: 0, index: 0) == .failure(.notVisible))
    }
}

@Suite("Finding strip buttons and insert slots in Console's window")
struct FindStripTests {
    @Test("the Twin X's ANALOG 1 name button is the first strip; the aux pane doesn't confuse the order")
    func realScreenTwinX() {
        #expect(Opener.findStrip(realScreen, for: target("ANALOG 1", device: 0, index: 0)) ==
                .success(CGRect(x: -1024, y: 1960, width: 96, height: 28)))
        #expect(Opener.findStrip(realScreen, for: target("ANALOG 1", device: 1, index: 0)) ==
                .success(CGRect(x: -640, y: 1960, width: 96, height: 28)))
    }

    @Test("works the same wherever the Console window is")
    func windowMoved() {
        let moved = mixer(["ANALOG 1", "ANALOG 2", "S/PDIF", "VIRTUAL 1/2", "ANALOG 1", "ANALOG 2", "ANALOG 3"], firstX: 300)
        #expect(Opener.findStrip(moved, for: target("ANALOG 1", device: 1, index: 0)) ==
                .success(CGRect(x: 300 + 4 * 96, y: 1960, width: 96, height: 28)))
    }

    @Test("Apollo x4 alone (2026-12-08): the MONITOR level readout in the name row is not a strip")
    func monitorReadoutIgnored() {
        // Only the online x4 shown. The MONITOR section's "-26.0 dB" readout is in the same row and
        // just as wide (96 pt) — it used to count as a 7th strip and was compared with TALKBACK (which
        // has no strip; the layout here keeps it, so this test guards the readout check on its own).
        let layout = StripLayout(devices: [
            ["ANALOG 1", "ANALOG 2", "ANALOG 3", "ANALOG 4", "S/PDIF", "VIRTUAL 1/2", "TALKBACK"],
            ["ANALOG 1", "ANALOG 2", "S/PDIF", "VIRTUAL 1", "VIRTUAL 2"],
            ["ANALOG 1", "ANALOG 2", "S/PDIF", "VIRTUAL 1", "VIRTUAL 2"],
            ["ANALOG 1", "ANALOG 2", "VIRTUAL 1", "VIRTUAL 2"],
        ], auxNames: ["AUX 1", "AUX 2"])
        let screen = mixer(["ANALOG 1", "ANALOG 2", "ANALOG 3", "ANALOG 4", "S/PDIF", "VIRTUAL 1/2"], firstX: 488)
            + [("MONITOR", CGRect(x: 2464, y: 1891, width: 96, height: 16)),
               ("-26.0 dB", CGRect(x: 2464, y: 1963, width: 96, height: 16))]
        #expect(Opener.findStrip(screen, for: target("ANALOG 1", device: 0, index: 0, layout: layout)) ==
                .success(CGRect(x: 488, y: 1960, width: 96, height: 28)))
        #expect(Opener.findStrip(screen, for: target("ANALOG 3", device: 0, index: 2, layout: layout)) ==
                .success(CGRect(x: 488 + 2 * 96, y: 1960, width: 96, height: 28)))
    }

    /// Console's left side as Accessibility reported it (2026-12-08): the plug-in browser (with its own
    /// CLOSE) and the Mixer Navigation panel.
    private let navPanel: [Button] = [
        ("ANALOG 1: INSERT 2", CGRect(x: 5, y: 60, width: 335, height: 36)),
        ("CLOSE", CGRect(x: 315, y: 68, width: 20, height: 20)),
        ("INPUTS", CGRect(x: 353, y: 114, width: 80, height: 25)),
        ("INSERTS", CGRect(x: 353, y: 139, width: 80, height: 25)),
        ("SENDS", CGRect(x: 353, y: 164, width: 80, height: 25)),
        ("FADER", CGRect(x: 353, y: 193, width: 80, height: 25)),
        ("OPEN", CGRect(x: 359, y: 230, width: 30, height: 28)),
        ("CLOSE", CGRect(x: 397, y: 230, width: 30, height: 28)),
        ("LARGE", CGRect(x: 359, y: 266, width: 30, height: 28)),
    ]

    @Test("Inserts row closed: the Mixer Navigation panel's OPEN button is found")
    func insertsOpenButtonFound() {
        let all = mixer(["ANALOG 1"], firstX: 488) + navPanel
        let i = Opener.insertsOpenButton(all)
        #expect(i.map { all[$0].title } == "OPEN")
        #expect(i.map { all[$0].rect } == CGRect(x: 359, y: 230, width: 30, height: 28))
    }

    @Test("no Mixer Navigation panel, or an OPEN elsewhere → nothing is pressed")
    func insertsOpenButtonMissing() {
        #expect(Opener.insertsOpenButton(mixer(["ANALOG 1"])) == nil)
        let noNav = navPanel.filter { $0.title != "INSERTS" }
        #expect(Opener.insertsOpenButton(noNav) == nil)
        let farOpen = navPanel.filter { $0.title != "OPEN" } + [("OPEN", CGRect(x: 900, y: 230, width: 30, height: 28))]
        #expect(Opener.insertsOpenButton(farOpen) == nil)
    }

    @Test("too little of a device on screen to be sure → refuse instead of guessing")
    func tooLittleVisible() {
        let edge = mixer(["ANALOG 1", "ANALOG 2", "S/PDIF", "VIRTUAL 1/2", "ANALOG 1"], firstX: 300)
        guard case .failure(let p) = Opener.findStrip(edge, for: target("ANALOG 1", device: 1, index: 0)) else {
            Issue.record("must not guess"); return
        }
        #expect(p.message.contains("Several"))
    }

    @Test("not on screen → a message asking to scroll it into view")
    func notOnScreen() {
        guard case .failure(let p) = Opener.findStrip(realScreen, for: target("LUNA", device: 3, index: 0)) else {
            Issue.record("expected failure"); return
        }
        #expect(p.message.contains("scroll it into view"))
    }

    @Test("aux strip: used only when exactly one is visible")
    func auxStrip() {
        #expect(Opener.findStrip(realScreen, for: target("AUX 1", device: 0, index: nil)) ==
                .success(CGRect(x: -306, y: 1960, width: 96, height: 28)))
        let twoAux = realScreen + [("AUX 1", CGRect(x: 500, y: 1960, width: 96, height: 28))]
        guard case .failure = Opener.findStrip(twoAux, for: target("AUX 1", device: 1, index: nil)) else {
            Issue.record("two AUX 1 strips must be refused"); return
        }
    }

    @Test("insert slots: four, top to bottom, ignoring the thin bar and titled buttons")
    func slots() {
        let strip = CGRect(x: -1024, y: 1960, width: 96, height: 28)
        let s = Opener.insertSlots(realScreen, above: strip)
        #expect(s.map(\.minY) == [1234, 1284, 1334, 1384])
        #expect(s.allSatisfy { $0.minX == -1024 })
    }

    @Test("insert slots: an extra untitled control of another height (e.g. a preamp slot) doesn't shift Insert 1")
    func slotsWithExtraControl() {
        let strip = CGRect(x: -1024, y: 1960, width: 96, height: 28)
        let extra = realScreen + [("", CGRect(x: -1024, y: 1190, width: 96, height: 36))]
        #expect(Opener.insertSlots(extra, above: strip).first?.minY == 1234)
    }

    /// An ANALOG strip exactly as Console 1.3 reported it on the user's Mac (the bug from 1.1):
    /// a "UNISON" label with the 96×48 Unison preamp slot under it, then the four inserts from y 437.
    private func analogStrip(unisonAt y: CGFloat) -> [Button] {
        [("", CGRect(x: 557, y: 138, width: 96, height: 5)),
         ("UNISON", CGRect(x: 557, y: y, width: 96, height: 16)),
         ("", CGRect(x: 557, y: y + 17, width: 96, height: 48)),
         ("", CGRect(x: 557, y: 437, width: 96, height: 48)),
         ("", CGRect(x: 557, y: 487, width: 96, height: 48)),
         ("", CGRect(x: 557, y: 537, width: 96, height: 48)),
         ("", CGRect(x: 557, y: 587, width: 96, height: 48)),
         ("AUX 1", CGRect(x: 557, y: 719, width: 96, height: 35)),
         ("AUX 2", CGRect(x: 557, y: 1044, width: 96, height: 35)),
         ("ANALOG 1", CGRect(x: 557, y: 1377, width: 96, height: 28))]
    }

    @Test("insert slots: the Unison preamp slot (same size as an insert) is not Insert 1", arguments: [173.0, 198.0])
    func unisonSlotSkipped(y: Double) {
        let strip = CGRect(x: 557, y: 1377, width: 96, height: 28)
        #expect(Opener.insertSlots(analogStrip(unisonAt: y), above: strip).map(\.minY) == [437, 487, 537, 587])
    }

    @Test("insert slots: a lone same-size slot apart from the stack is ignored even without its label")
    func loneSlotWithoutLabel() {
        let strip = CGRect(x: 557, y: 1377, width: 96, height: 28)
        let noLabel = analogStrip(unisonAt: 173).filter { $0.title != "UNISON" }
        #expect(Opener.insertSlots(noLabel, above: strip).map(\.minY) == [437, 487, 537, 587])
    }

    @Test("insert slots: Inserts row closed on an ANALOG strip → none (never the Unison slot)")
    func unisonOnly() {
        let strip = CGRect(x: 557, y: 1377, width: 96, height: 28)
        let unisonOnly = analogStrip(unisonAt: 173).filter { !($0.title.isEmpty && $0.rect.minY >= 437) }
        #expect(Opener.insertSlots(unisonOnly, above: strip).isEmpty)
    }

    @Test("insert slots hidden (Inserts row closed) → none")
    func slotsHidden() {
        let noInserts = realScreen.filter { !($0.title.isEmpty && $0.rect.height == 48) }
        #expect(Opener.insertSlots(noInserts, above: CGRect(x: -1024, y: 1960, width: 96, height: 28)).isEmpty)
    }
}

@Suite("Show / hide decisions")
struct WindowPlanTests {
    private let a = target("ANALOG 1", device: 0, index: 0)
    private let b = target("ANALOG 2", device: 0, index: 1)

    private func actions(_ p: [(Opener.Target, Opener.Action)]) -> [String] {
        p.map { "\($0.0.windowTitle):\($0.1)" }
    }

    @Test("toggle: closed → open, open → close")
    func toggle() {
        #expect(actions(Opener.plan([a], openTitles: [], mode: .toggle)) == ["ANALOG 1, Insert 1:open"])
        #expect(actions(Opener.plan([a], openTitles: ["ANALOG 1, Insert 1"], mode: .toggle)) == ["ANALOG 1, Insert 1:close"])
    }

    @Test("Console hidden (⌘H) with the window open: toggle and show raise it, hide still closes it")
    func consoleHidden() {
        let t = target("ANALOG 1", device: 0, index: 0)
        let open: Set = [t.windowTitle]
        #expect(actions(Opener.plan([t], openTitles: open, consoleHidden: true, mode: .toggle)) == ["ANALOG 1, Insert 1:raise"])
        #expect(actions(Opener.plan([t], openTitles: open, consoleHidden: true, mode: .show)) == ["ANALOG 1, Insert 1:raise"])
        #expect(actions(Opener.plan([t], openTitles: open, consoleHidden: true, mode: .hide)) == ["ANALOG 1, Insert 1:close"])
        #expect(actions(Opener.plan([t], openTitles: [], consoleHidden: true, mode: .toggle)) == ["ANALOG 1, Insert 1:open"])
    }

    @Test("toggle with two targets: if any window is open, hide the open ones (never open the other)")
    func toggleMixed() {
        #expect(actions(Opener.plan([a, b], openTitles: ["ANALOG 2, Insert 1"], mode: .toggle)) == ["ANALOG 2, Insert 1:close"])
    }

    @Test("show: brings an open window forward instead of clicking (which would close it)")
    func showOpen() {
        #expect(actions(Opener.plan([a, b], openTitles: ["ANALOG 1, Insert 1"], mode: .show)) ==
                ["ANALOG 1, Insert 1:raise", "ANALOG 2, Insert 1:open"])
    }

    @Test("hide: nothing to do when already hidden")
    func hideClosed() {
        #expect(Opener.plan([a, b], openTitles: [], mode: .hide).isEmpty)
    }

    @Test("two targets with the same window title are only acted on once (a second click would reopen it)")
    func duplicateTitles() {
        let a2 = target("ANALOG 1", device: 1, index: 0)
        #expect(actions(Opener.plan([a, a2], openTitles: ["ANALOG 1, Insert 1"], mode: .hide)) == ["ANALOG 1, Insert 1:close"])
        #expect(actions(Opener.plan([a, a2], openTitles: [], mode: .toggle)) == ["ANALOG 1, Insert 1:open"])
    }

    @Test("window titles use the 1-based insert number")
    func title() {
        #expect(target("VIRTUAL 1/2", device: 0, index: 3, slot: 2).windowTitle == "VIRTUAL 1/2, Insert 3")
    }
}
