import AppKit
import ApplicationServices

/// Shows / hides a plug-in's editor window in UAD Console. Console has no MIDI or network command
/// for this, so it presses the insert slot through the macOS Accessibility API — exactly like a click.
/// Console's insert slot is itself a toggle: pressing it opens the window, pressing again closes it.
/// (Plug-in windows expose no close/minimize button to Accessibility, so the slot is the only way.)
///
/// How Console 1.3 looks to Accessibility (verified): every channel strip is a column of buttons;
/// the strip's name ("ANALOG 1") is a titled button at the bottom, the insert slots are untitled
/// buttons of the same x/width above it (Insert 1 on top). Only strips on screen are exposed.
/// A plug-in window is titled "<strip>, Insert <n>", e.g. "ANALOG 1, Insert 1".
enum ConsoleWindowOpener {
    static let bundleID = "com.uaudio.console3"
    /// All Accessibility work runs here: serial (no overlapping clicks) and off the main thread
    /// (AX calls into another app can block).
    private static let queue = DispatchQueue(label: "ATPresets.ConsoleAX", qos: .userInitiated)

    struct Target: Sendable, Equatable {
        let stripName: String
        let slot: Int              // 0-based insert index
        let layout: StripLayout
        let device: Int            // index into layout.devices
        let index: Int?            // index within that device's strips; nil = aux strip
        var windowTitle: String { "\(stripName), Insert \(slot + 1)" }
    }

    enum Mode { case toggle, show, hide }
    enum Outcome: Equatable { case opened(String), raised(String), closed(String), failed(String) }
    enum Action: Equatable { case raise, open, close }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows macOS's "allow Accessibility" prompt (only if not yet allowed).
    static func requestTrust() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private static var consoleApp: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    // MARK: - Decisions (pure, unit-tested)

    /// What to do for each target. Toggle: if any target window is showing, hide all; otherwise show all.
    /// Targets whose windows share a title can't be told apart, so only the first of them is used.
    /// `consoleHidden`: Console is hidden (⌘H) — its windows still exist but nobody sees them, so a
    /// toggle shows them (un-hide + raise) instead of closing a window that isn't visible.
    static func plan(_ targets: [Target], openTitles: Set<String>, consoleHidden: Bool = false,
                     mode: Mode) -> [(Target, Action)] {
        var seen = Set<String>()
        let unique = targets.filter { seen.insert($0.windowTitle).inserted }
        let show: Bool
        switch mode {
        case .show: show = true
        case .hide: show = false
        case .toggle: show = consoleHidden || !unique.contains { openTitles.contains($0.windowTitle) }
        }
        return unique.compactMap { t in
            let isOpen = openTitles.contains(t.windowTitle)
            if show { return (t, isOpen ? .raise : .open) }
            return isOpen ? (t, .close) : nil   // already hidden
        }
    }

    enum LocateError: Error, Equatable { case notVisible, ambiguous }

    /// Finds the target strip among the strips visible on screen (left → right).
    /// The device's own run of strip names must line up with what's visible around the target, and no
    /// other device's strips may fit the same spot — otherwise it refuses rather than click a strip that
    /// might belong to another device. Only part of a device's strips needs to be on screen.
    static func locateStrip(visible: [String], layout: StripLayout, device: Int, index: Int) -> Result<Int, LocateError> {
        guard layout.devices.indices.contains(device), layout.devices[device].indices.contains(index) else {
            return .failure(.notVisible)
        }
        func fits(_ strips: [String], _ i: Int, at p: Int) -> Bool {
            for (k, name) in strips.enumerated() {
                let q = p - i + k
                if visible.indices.contains(q), visible[q] != name { return false }
            }
            return true
        }
        let name = layout.devices[device][index]
        let spots = visible.indices.filter { visible[$0] == name && fits(layout.devices[device], index, at: $0) }
        guard !spots.isEmpty else { return .failure(.notVisible) }
        guard spots.count == 1 else { return .failure(.ambiguous) }
        let p = spots[0]
        for (d, strips) in layout.devices.enumerated() {
            for (i, n) in strips.enumerated() where n == name && (d, i) != (device, index) {
                if fits(strips, i, at: p) { return .failure(.ambiguous) }
            }
        }
        return .success(p)
    }

    /// Insert slots of one strip, top → bottom: untitled buttons in the strip's column above its name
    /// button. Other untitled controls in the column (e.g. a thin bar or a preamp slot) are ignored by
    /// keeping only the most common button height.
    ///
    /// ANALOG strips also have a Unison preamp slot above the inserts: an untitled button of exactly
    /// the inserts' size, directly under a small "UNISON" label. It is not an insert, so slots sitting
    /// right under a titled label are skipped, and only the longest evenly stacked run of slots counts
    /// (the inserts are one stack; a preamp slot stands apart).
    static func insertSlots(_ buttons: [(title: String, rect: CGRect)], above strip: CGRect) -> [CGRect] {
        func inColumn(_ r: CGRect) -> Bool { abs(r.minX - strip.minX) < 2 && abs(r.width - strip.width) < 2 }
        let labels = buttons.filter { !$0.title.isEmpty && inColumn($0.rect) && $0.rect.maxY <= strip.minY }.map(\.rect)
        let column = buttons.filter {
            $0.title.isEmpty && inColumn($0.rect)
                && $0.rect.height >= 14 && $0.rect.height <= 80 && $0.rect.maxY <= strip.minY
        }.map(\.rect).filter { slot in
            !labels.contains { $0.height < slot.height && slot.minY - $0.maxY >= -1 && slot.minY - $0.maxY <= 6 }
        }
        let byHeight = Dictionary(grouping: column) { Int($0.height.rounded()) }
        guard let common = byHeight.max(by: { a, b in
            a.value.count != b.value.count ? a.value.count < b.value.count : a.key < b.key
        }) else { return [] }
        // Split into runs of touching slots (a few points apart) and keep the longest (ties: the lower one).
        var runs: [[CGRect]] = []
        for r in common.value.sorted(by: { $0.minY < $1.minY }) {
            if let last = runs.last?.last, r.minY - last.maxY <= 12 { runs[runs.count - 1].append(r) } else { runs.append([r]) }
        }
        return runs.max { $0.count != $1.count ? $0.count < $1.count : $0[0].minY < $1[0].minY } ?? []
    }

    struct StripProblem: Error, Equatable { let message: String }

    /// The strip name button of the target, or why it can't be used.
    static func findStrip(_ buttons: [(title: String, rect: CGRect)], for t: Target) -> Result<CGRect, StripProblem> {
        let notVisible = StripProblem(message: "“\(t.stripName)” is not visible in Console's mixer — scroll it into view")
        let ambiguous = StripProblem(message: "Several “\(t.stripName)” strips could match — scroll Console so the right one is clearly in view")
        // Strip name buttons sit in the bottom-most row carrying this name (the same text can also
        // appear higher up, e.g. "AUX 1" send buttons).
        // Only buttons of exactly the name buttons' size count: the MONITOR section's level readout
        // ("-26.0 dB") sits in the same row and is just as wide, but much lower.
        let named = buttons.filter { $0.title == t.stripName }
        guard let rowY = named.map(\.rect.minY).max(),
              let size = named.first(where: { abs($0.rect.minY - rowY) < 4 })?.rect.size else {
            return .failure(notVisible)
        }
        let row = buttons.filter {
            !$0.title.isEmpty && abs($0.rect.minY - rowY) < 4
                && abs($0.rect.width - size.width) < 2 && abs($0.rect.height - size.height) < 2
        }

        guard let index = t.index else {
            // Aux strip: only safe when exactly one strip with this name is visible.
            let auxes = row.filter { $0.title == t.stripName }
            return auxes.count == 1 ? .success(auxes[0].rect) : .failure(auxes.isEmpty ? notVisible : ambiguous)
        }
        let inputs = row.filter { !t.layout.auxNames.contains($0.title) }.sorted { $0.rect.minX < $1.rect.minX }
        switch locateStrip(visible: inputs.map(\.title), layout: t.layout, device: t.device, index: index) {
        case .success(let p): return .success(inputs[p].rect)
        case .failure(.notVisible): return .failure(notVisible)
        case .failure(.ambiguous): return .failure(ambiguous)
        }
    }

    // MARK: - Doing it

    /// Shows or hides the targets' windows (see `plan`). Completion runs on the main thread.
    /// Console is never activated: only the plug-in window is raised, so it floats in front while
    /// ATPresets stays in front of Console's mixer window and keeps the keyboard (⌘ shortcuts).
    static func perform(_ targets: [Target], mode: Mode, completion: @escaping ([Outcome]) -> Void) {
        guard let app = consoleApp else {
            completion([.failed("UAD Console is not running")])
            return
        }
        let pid = app.processIdentifier
        queue.async {
            let appEl = element(pid)
            let steps = plan(targets, openTitles: Set(windowTitles(appEl)), consoleHidden: app.isHidden, mode: mode)
            let showing = steps.contains { $0.1 != .close }
            if showing, app.isHidden {
                // Un-hiding brings all of Console back; put our own windows back on top of its mixer.
                DispatchQueue.main.sync { _ = app.unhide() }
                for _ in 0..<20 where app.isHidden { Thread.sleep(forTimeInterval: 0.05) }
                Thread.sleep(forTimeInterval: 0.25)   // let its windows finish coming back
                DispatchQueue.main.sync {
                    for w in NSApp.windows where w.isVisible && w.level == .normal { w.orderFrontRegardless() }
                }
            }
            let outcomes: [Outcome] = steps.map { t, action in
                switch action {
                case .raise: return raise(t, appEl)
                case .open: return pressSlot(t, appEl, expectOpen: true)
                case .close: return pressSlot(t, appEl, expectOpen: false)
                }
            }
            // A freshly opened plug-in window of a background app may land behind other windows.
            for case .opened(let title) in outcomes { raise(title, appEl) }
            DispatchQueue.main.async { completion(outcomes) }
        }
    }

    /// Which of the targets' windows are showing right now (nil = Console not running / no permission).
    /// While Console is hidden (⌘H) none are: the button then offers "Show".
    static func openTargets(_ targets: [Target], completion: @escaping (Set<String>?) -> Void) {
        guard isTrusted, let app = consoleApp else { completion(nil); return }
        let pid = app.processIdentifier
        queue.async {
            let open = app.isHidden ? []
                : Set(windowTitles(element(pid))).intersection(targets.map(\.windowTitle))
            DispatchQueue.main.async { completion(open) }
        }
    }

    // MARK: - Accessibility work (on `queue`)

    private static func element(_ pid: pid_t) -> AXUIElement {
        let e = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(e, 1.5)
        return e
    }

    private static func raise(_ t: Target, _ appEl: AXUIElement) -> Outcome {
        raise(t.windowTitle, appEl)
        return .raised(t.windowTitle)
    }

    /// Brings one window to the very front without activating its app.
    private static func raise(_ windowTitle: String, _ appEl: AXUIElement) {
        if let w = windows(appEl).first(where: { title($0) == windowTitle }) {
            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        }
    }

    /// The OPEN button of Console's Mixer Navigation panel, which opens the Inserts row: it sits under
    /// the panel's INPUTS / INSERTS / SENDS / FADER buttons, in the same column. (Console 1.3 has no
    /// menu command for it.) nil when the panel is hidden.
    static func insertsOpenButton(_ buttons: [(title: String, rect: CGRect)]) -> Int? {
        guard let nav = buttons.first(where: { $0.title == "INSERTS" })?.rect else { return nil }
        let candidates = buttons.indices.filter {
            let r = buttons[$0].rect
            return buttons[$0].title == "OPEN" && r.minY > nav.maxY && r.minY - nav.maxY < 150
                && r.minX >= nav.minX - 10 && r.maxX <= nav.maxX + 10
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    static let insertsClosedMessage = "Insert slots not visible — open Console's Inserts row (Mixer Navigation › OPEN)"

    private static func pressSlot(_ t: Target, _ appEl: AXUIElement, expectOpen: Bool) -> Outcome {
        let wins = windows(appEl)
        guard let main = wins.first(where: { title($0).hasPrefix("UAD Console") }) ?? wins.max(by: { area($0) < area($1) }) else {
            return .failed("No UAD Console window found")
        }
        var elements: [AXUIElement] = []
        var buttons: [(title: String, rect: CGRect)] = []
        var slots: [CGRect] = []
        func scan() -> StripProblem? {
            elements = []; buttons = []
            collectButtons(main, elements: &elements, buttons: &buttons)
            switch findStrip(buttons, for: t) {
            case .success(let strip): slots = insertSlots(buttons, above: strip); return nil
            case .failure(let why): slots = []; return why
            }
        }
        if let why = scan() { return .failed(why.message) }
        // Inserts row closed (no slots at all): open it (as the user would), then look again. Also
        // when hiding: the slot is the only way to close a plug-in window. If some slots are showing,
        // the row is already open — pressing OPEN again could close it.
        if slots.isEmpty, let open = insertsOpenButton(buttons) {
            AXUIElementPerformAction(elements[open], kAXPressAction as CFString)
            for _ in 0..<10 {
                Thread.sleep(forTimeInterval: 0.1)
                if let why = scan() { return .failed(why.message) }
                if t.slot < slots.count { break }
            }
        }
        guard t.slot < slots.count,
              let i = buttons.firstIndex(where: { $0.title.isEmpty && $0.rect == slots[t.slot] }) else {
            return .failed(insertsClosedMessage)
        }

        let err = AXUIElementPerformAction(elements[i], kAXPressAction as CFString)
        guard err == .success else { return .failed("Console refused the click (AX error \(err.rawValue))") }

        // Confirm the window really opened / closed.
        for _ in 0..<25 {   // plug-in editors can take a moment to build their window
            Thread.sleep(forTimeInterval: 0.1)
            if windowTitles(appEl).contains(t.windowTitle) == expectOpen {
                return expectOpen ? .opened(t.windowTitle) : .closed(t.windowTitle)
            }
        }
        return .failed("Clicked \(t.windowTitle), but the plug-in window did not \(expectOpen ? "open" : "close")")
    }

    private static func attr(_ e: AXUIElement, _ k: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil
    }

    private static func windows(_ app: AXUIElement) -> [AXUIElement] {
        (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    }

    private static func windowTitles(_ app: AXUIElement) -> [String] { windows(app).map(title) }

    private static func title(_ e: AXUIElement) -> String { (attr(e, kAXTitleAttribute) as? String) ?? "" }

    private static func rect(_ e: AXUIElement) -> CGRect {
        var p = CGPoint.zero, s = CGSize.zero
        if let v = attr(e, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
        if let v = attr(e, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &s) }
        return CGRect(origin: p, size: s)
    }

    private static func area(_ e: AXUIElement) -> CGFloat { let r = rect(e); return r.width * r.height }

    private static func collectButtons(_ e: AXUIElement, elements: inout [AXUIElement],
                                       buttons: inout [(title: String, rect: CGRect)], depth: Int = 0) {
        guard depth < 40 else { return }
        if (attr(e, kAXRoleAttribute) as? String) == kAXButtonRole {
            elements.append(e)
            buttons.append((title(e), rect(e)))
        }
        for c in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            collectButtons(c, elements: &elements, buttons: &buttons, depth: depth + 1)
        }
    }
}
