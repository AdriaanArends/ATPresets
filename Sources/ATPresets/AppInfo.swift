import Foundation

/// Version and build time, shown in the window title so it's clear which build is open.
enum AppInfo {
    /// CFBundleShortVersionString, or "dev" for a bare binary (swift run / tests) without an Info.plist.
    /// Plus ATReleaseLabel when set (e.g. "1.3 BETA"); remove that key for a final release.
    static let version: String = withLabel(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
                                           Bundle.main.infoDictionary?["ATReleaseLabel"] as? String)

    static func withLabel(_ version: String, _ label: String?) -> String {
        guard let l = label?.trimmingCharacters(in: .whitespaces), !l.isEmpty else { return version }
        return "\(version) \(l)"
    }

    /// When this build was made: stamped into Info.plist (ATBuildDate) by build.sh / package.sh,
    /// otherwise the time the executable was written.
    static let buildDate: Date? = {
        if let s = Bundle.main.infoDictionary?["ATBuildDate"] as? String,
           let d = ISO8601DateFormatter().date(from: s) { return d }
        guard let url = Bundle.main.executableURL else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }()

    /// "1.1 (16 Nov 2026, 20:30)" in the Mac's own date format.
    static func versionLabel(buildDate: Date? = buildDate, version: String = version) -> String {
        guard let buildDate else { return version }
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return "\(version) (\(f.string(from: buildDate)))"
    }

    static let label = versionLabel()
}
