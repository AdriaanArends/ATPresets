import SwiftUI

/// SHOW mode main area: only what matters on stage — preset name, bypass state, key, notes.
/// Everything is read-only except the bypass tile (click = ⌘B).
struct ShowView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let p = model.selectedPreset {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(positionText)
                            .font(.title3.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(p.name.isEmpty ? "Untitled" : p.name)
                            .font(.system(size: 64, weight: .bold))
                            .lineLimit(2)
                            .minimumScaleFactor(0.4)
                    }
                    Spacer(minLength: 0)
                    AutoTuneWindowButton(alignment: .trailing)
                        .frame(maxWidth: 260, alignment: .trailing)
                }

                HStack(spacing: 16) {
                    ShowBypassTile()
                    ShowTile(caption: "KEY", value: p.keyName(model.config.params), tint: .accentColor)
                }
                .frame(height: 150)

                VStack(alignment: .leading, spacing: 8) {
                    Text("NOTES").font(.headline).foregroundStyle(.secondary)
                    ScrollView {
                        Group {
                            if p.notes.isEmpty {
                                Text("No notes for this song.").foregroundStyle(.tertiary)
                            } else {
                                Text(p.notes)
                            }
                        }
                        .font(.system(size: 24))
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(16)
                    }
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.08)))
                }
                .frame(maxHeight: .infinity)
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ContentUnavailableView(model.currentSetlist == nil ? "No setlist" : model.presets.isEmpty ? "Setlist is empty" : "No song selected",
                                   systemImage: "music.mic",
                                   description: Text(model.currentSetlist == nil ? "Create or open a setlist in PRESET mode (⌘1)."
                                                     : "Add songs with Add (⇧⌘A) — nothing is sent until you select one."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var positionText: String {
        guard let i = model.selectedIndex else { return "" }
        return "SONG \(i + 1) / \(model.presets.count)"
    }
}

private struct ShowTile: View {
    let caption: String
    let value: String
    var detail: String? = nil
    let tint: Color

    var body: some View {
        VStack(spacing: 6) {
            Text(caption).font(.headline).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 52, weight: .heavy))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
            if let detail {
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 14).fill(tint.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(tint.opacity(0.6), lineWidth: 2))
    }
}

private struct ShowBypassTile: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let status = model.bypassStatus
        Button { model.toggleBypass() } label: {
            ShowTile(caption: "BYPASS", value: value(status), detail: detail(status), tint: tint(status))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(status == .unavailable)
        .help("Click or ⌘B to toggle the Auto-Tune Bypass switch in UAD Console")
    }

    private func value(_ s: AppModel.BypassStatus) -> String {
        switch s {
        case .unavailable: return "—"
        case .active: return "OFF"
        case .bypassed: return "ON"
        case .mixed: return "MIXED"
        }
    }

    private func detail(_ s: AppModel.BypassStatus) -> String {
        switch s {
        case .unavailable: return model.consoleState == .connected ? "No Auto-Tune selected" : "UAD Console not reachable"
        case .active: return "Auto-Tune active"
        case .bypassed: return "Auto-Tune bypassed"
        case .mixed: return "Some instances bypassed"
        }
    }

    private func tint(_ s: AppModel.BypassStatus) -> Color {
        switch s {
        case .unavailable: return .gray
        case .active: return .green
        case .bypassed: return .red
        case .mixed: return .orange
        }
    }
}
