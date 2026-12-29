import AppKit

/// Debug hook for visual checks without screen-recording permission:
///   ATPRESETS_SNAPSHOT=/path/prefix ATPRESETS_SCENARIO="clear,new,open:LUNA" ATPresets
/// Captures the window after launch and after each scenario step as <prefix>-<n>-<step>.png, then quits.
extension AppModel {
    @MainActor private static var printedLogID = 0

    func scheduleSnapshot(to prefix: String) {
        let steps = (ProcessInfo.processInfo.environment["ATPRESETS_SCENARIO"] ?? "")
            .split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            if let w = NSApp.windows.first(where: { $0.isVisible }) {
                w.setContentSize(NSSize(width: 1140, height: 900))
            }
            self.runSnapshotSteps(["start"] + steps, index: 0, prefix: prefix)
        }
    }

    private func runSnapshotSteps(_ steps: [String], index: Int, prefix: String) {
        guard index < steps.count else { NSApp.terminate(nil); return }
        let step = steps[index]
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts[0] {
        case "clear": clearSetlist()
        case "new": if parts.count > 1 { createSetlist(parts[1]) }
        case "open": if parts.count > 1 { openSetlist(parts[1]) }
        case "setlisttab": sidebarTab = .setlist
        case "library": sidebarTab = .library
        case "librarysearch": librarySearch = parts.count > 1 ? parts[1] : ""
        case "selectlib":   // selectlib:<preset name>
            if parts.count > 1, let p = library.first(where: { $0.name == parts[1] }) { selectInLibrary(p.id) }
        case "selectall": selectInLibrary(Set(library.map(\.id)))
        case "artist": filterLibrary(parts.count > 1 ? .artist(parts[1]) : .all)
        case "picker": openPicker()
        case "pickersearch": picker?.search = parts.count > 1 ? parts[1] : ""
        case "pickerdown": pickerMoveHighlight(1)
        case "pickersubmit": pickerSubmit()
        case "closepicker": picker = nil
        case "add": addPreset()
        case "delete": deleteSelected()
        case "hidemonitor": showMonitor = false
        case "showmonitor": showMonitor = true
        case "show": setMode(.show)
        case "preset": setMode(.preset)
        case "autotune": toggleAutoTuneWindow()
        case "wait": break
        case "front":      // make this app frontmost, as when the user clicks in it
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.isVisible }?.makeKeyAndOrderFront(nil)
        case "zorder":     // prints this app's and Console's windows front → back, and the active app
            Self.printZOrder()
        case "printlog":   // prints the Console / Auto-Tune lines of the monitor log to stdout
            for l in log where l.dir == .uac && l.id > Self.printedLogID { print(l.time, l.text) }
            Self.printedLogID = log.last?.id ?? Self.printedLogID
            fflush(stdout)
        case "import": if parts.count > 1 { Task { await beginImport(URL(fileURLWithPath: parts[1])) } }
        case "applyimport": applyImport()
        case "ccmap": setupTab = .ccMap
        case "connections": setupTab = .connections
        default: break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            Self.capture(to: "\(prefix)-\(index)-\(step.replacingOccurrences(of: ":", with: "_")).png")
            self?.runSnapshotSteps(steps, index: index + 1, prefix: prefix)
        }
    }

    private static func printZOrder() {
        let me = ProcessInfo.processInfo.processIdentifier
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let names: [String] = list.compactMap { w in
            let layer = w[kCGWindowLayer as String] as? Int ?? -1
            guard (0...8).contains(layer) else { return nil }   // normal (0) and floating (3) windows
            let pid = w[kCGWindowOwnerPID as String] as? pid_t
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            let b = w[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
            if pid == me { return "ME" }
            guard owner == "UAD Console" else { return nil }
            return (b["Width"] ?? 0) >= 2000 ? "mixer" : "plugin[layer \(layer)]"
        }
        print("   z:", names.joined(separator: " > "), "| active:", NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")
        fflush(stdout)
    }

    private static func capture(to path: String) {
        let main = NSApp.windows.first { $0.isVisible && $0.sheetParent == nil }
        guard let view = (main?.attachedSheet ?? main)?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
