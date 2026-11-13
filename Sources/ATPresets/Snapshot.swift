import AppKit

/// Debug hook for visual checks without screen-recording permission:
///   ATPRESETS_SNAPSHOT=/path/prefix ATPRESETS_SCENARIO="clear,new,open:LUNA" ATPresets
/// Captures the window after launch and after each scenario step as <prefix>-<n>-<step>.png, then quits.
extension AppModel {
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
        case "new": newSetlist()
        case "open": if parts.count > 1 { openSetlist(parts[1]) }
        case "save": if parts.count > 1 { saveSetlist(as: parts[1]) }
        case "add": addPreset()
        case "delete": deleteSelected()
        case "hidemonitor": showMonitor = false
        case "showmonitor": showMonitor = true
        case "show": setMode(.show)
        case "preset": setMode(.preset)
        case "ccmap": setupTab = .ccMap
        case "connections": setupTab = .connections
        default: break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            Self.capture(to: "\(prefix)-\(index)-\(step.replacingOccurrences(of: ":", with: "_")).png")
            self?.runSnapshotSteps(steps, index: index + 1, prefix: prefix)
        }
    }

    private static func capture(to path: String) {
        guard let view = NSApp.windows.first(where: { $0.isVisible })?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
