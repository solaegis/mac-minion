import AppKit
import MacMinionKit
import SwiftUI

/// Esc Settings from Gameplay through Accessibility: desired values written into EsoMacMinion requests.
struct EscSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var confirmClearOverrides = false

    var body: some View {
        @Bindable var model = model
        let folder = model.gameFolder
        VStack(spacing: 0) {
            bar(folder)
            Divider()
            if model.companionSnapshot == nil {
                ContentUnavailableView(
                    String(localized: "Install ESO Mac Minion"),
                    systemImage: "puzzlepiece.extension",
                    description: Text("Esc Settings apply through the companion addon on the next character login.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                form(folder)
            }
        }
        .task { folder.loadEscSettings() }
        .confirmationDialog(
            String(localized: "Use All characters for every Esc Setting?"),
            isPresented: $confirmClearOverrides,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Clear Per-Character Overrides"), role: .destructive) {
                folder.setEscSettingsScope(.allCharacters, clearCharacterOverrides: true)
            }
            Button(String(localized: "Keep Overrides"), role: .cancel) {
                folder.setEscSettingsScope(.allCharacters, clearCharacterOverrides: false)
            }
        } message: {
            Text("Removes individual character choices from the companion SavedVariables so only the shared All-characters map remains.")
        }
    }

    private func bar(_ folder: GameFolderModel) -> some View {
        HStack(spacing: Space.md) {
            Picker(String(localized: "Panel"), selection: Bindable(folder).escSettingsPanel) {
                ForEach(GameSettingsCatalog.panels, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
            .fixedSize()
            .gridProbe("esc-settings-panel", area: "esc-settings-bar", edge: nil)

            Picker(String(localized: "Scope"), selection: Binding(
                get: { folder.escSettingsScope },
                set: { newValue in
                    if case .allCharacters = newValue, !folder.escSettingsDraft.characters.isEmpty {
                        confirmClearOverrides = true
                    } else {
                        folder.setEscSettingsScope(newValue, clearCharacterOverrides: false)
                    }
                }
            )) {
                Text(String(localized: "All characters")).tag(GameFolderModel.EscSettingsScope.allCharacters)
                ForEach(folder.escSettingsCharacters, id: \.id) { row in
                    Text(row.name).tag(GameFolderModel.EscSettingsScope.character(row.id))
                }
            }
            .pickerStyle(.menu)
            .fixedSize()

            TextField(String(localized: "Filter settings"), text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 240)
            Spacer(minLength: Space.md)
            let edits = folder.escSettingsEdits
            if edits > 0 {
                Text(String(localized: "\(edits) settings")).font(.callout).foregroundStyle(.secondary)
            }
            Button(String(localized: "Revert")) { folder.revertEscSettings() }
                .disabled(edits == 0)
            Button(String(localized: "Save")) { Task { await folder.saveEscSettings() } }
                .buttonStyle(.borderedProminent)
                .disabled(edits == 0 || model.gameIsRunning || model.backupBusy != nil)
                .help(model.gameIsRunning
                      ? String(localized: "Quit Elder Scrolls Online first")
                      : String(localized: "Write desired Esc Settings into EsoMacMinion for the next login"))
        }
        .padding(.horizontal, Space.margin)
        .padding(.vertical, Space.sm)
        .background(.bar)
        .gridArea("esc-settings-bar")
    }

    private func form(_ folder: GameFolderModel) -> some View {
        let entries = GameSettingsCatalog.entries(panel: folder.escSettingsPanel)
            .filter {
                search.isEmpty
                    || $0.label.localizedCaseInsensitiveContains(search)
                    || ($0.header ?? "").localizedCaseInsensitiveContains(search)
                    || $0.key.localizedCaseInsensitiveContains(search)
            }
        var headers: [String?] = [nil]
        for entry in entries where !headers.contains(entry.header) { headers.append(entry.header) }

        return Form {
            if folder.hasAccountSettingsAddon {
                Section {
                    Label(
                        String(localized: "AccountSettings is installed. MacMinion applies after login so its desired values win for requested keys; turn off AccountSettings sync if they fight."),
                        systemImage: "exclamationmark.triangle"
                    )
                    .foregroundStyle(.secondary)
                    .font(.callout)
                }
            }
            if model.companionSnapshot?.gameSettingsObserved.characters.isEmpty != false {
                Section {
                    Text(String(localized: "Log in once with ESO Mac Minion enabled to refresh observed values. Saved desired settings still apply on the next login."))
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
            }
            ForEach(headers, id: \.self) { header in
                let rows = entries.filter { $0.header == header }
                if !rows.isEmpty {
                    Section(header ?? folder.escSettingsPanel) {
                        ForEach(rows) { entry in
                            EscSettingRow(folder: folder, entry: entry)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .gridArea("esc-settings")
        .overlay {
            if entries.isEmpty, !search.isEmpty { ContentUnavailableView.search(text: search) }
        }
    }
}

private struct EscSettingRow: View {
    let folder: GameFolderModel
    let entry: GameSettingsCatalogEntry

    private var value: String {
        folder.escSettingValue(entry.key) ?? defaultValue
    }

    private var defaultValue: String {
        switch entry.controlType {
        case .checkbox: return "0"
        case .slider: return String(entry.min ?? 0)
        case .finiteList: return entry.choiceValues.first ?? "0"
        case .color: return "ffffffff"
        }
    }

    private var pending: Bool {
        let desired: String? = switch folder.escSettingsScope {
        case .allCharacters: folder.escSettingsDraft.account[entry.key]
        case .character(let id): folder.escSettingsDraft.value(key: entry.key, characterID: id)
        }
        return desired != nil
    }

    var body: some View {
        HStack(alignment: .center, spacing: Space.sm) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.xs) {
                    Text(entry.label)
                    if case .allCharacters = folder.escSettingsScope, folder.escSettingDiverges(entry.key) {
                        Text(String(localized: "Mixed"))
                            .font(.caption2)
                            .padding(.horizontal, Space.sm)
                            .padding(.vertical, Space.xs)
                            .background(.quaternary, in: Capsule())
                    }
                    if pending {
                        Image(systemName: "clock")
                            .foregroundStyle(.secondary)
                            .help(String(localized: "Applies next login"))
                    }
                }
                if let tip = entry.tooltip, !tip.isEmpty {
                    Text(tip).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: Space.sm)
            control
                .frame(minWidth: 120, alignment: .trailing)
        }
    }

    @ViewBuilder
    private var control: some View {
        switch entry.controlType {
        case .checkbox:
            Toggle("", isOn: Binding(
                get: { value == "1" || value.lowercased() == "true" },
                set: { folder.setEscSetting(entry.key, to: $0 ? "1" : "0") }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
        case .slider:
            let minV = entry.min ?? 0
            let maxV = entry.max ?? 1
            let step = entry.step ?? 0.01
            HStack {
                Slider(
                    value: Binding(
                        get: { Double(value) ?? minV },
                        set: { folder.setEscSetting(entry.key, to: stringValue($0)) }
                    ),
                    in: minV...maxV,
                    step: step
                )
                Text(value).font(.caption.monospacedDigit()).frame(width: 48, alignment: .trailing)
            }
            .frame(width: 220)
        case .finiteList:
            let labels = entry.choiceLabels
            let values = entry.choiceValues
            Picker("", selection: Binding(
                get: {
                    if values.contains(value) { return value }
                    if let i = Int(value), values.indices.contains(i) { return values[i] }
                    return values.first ?? value
                },
                set: { folder.setEscSetting(entry.key, to: $0) }
            )) {
                ForEach(Array(values.enumerated()), id: \.offset) { index, token in
                    let label = labels.indices.contains(index) ? labels[index] : GameSettingsCatalogEntry.prettyFallback(token)
                    Text(label).tag(token)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: 220)
        case .color:
            ColorPicker("", selection: Binding(
                // hig: ok fallback when the client hex is unknown; ColorPicker needs a concrete Color
                get: { Color(argbHex: value) ?? Color.primary },
                set: { folder.setEscSetting(entry.key, to: $0.argbHex) }
            ), supportsOpacity: true)
            .labelsHidden()
        }
    }

    private func stringValue(_ d: Double) -> String {
        if d == d.rounded() { return String(Int(d)) }
        return String(d)
    }
}

private extension GameSettingsCatalogEntry {
    static func prettyFallback(_ name: String) -> String {
        name.replacingOccurrences(of: "_", with: " ").lowercased().capitalized
    }
}

private extension Color {
    init?(argbHex: String) {
        var hex = argbHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 8, let value = UInt32(hex, radix: 16) else { return nil }
        let a = Double((value >> 24) & 0xff) / 255
        let r = Double((value >> 16) & 0xff) / 255
        let g = Double((value >> 8) & 0xff) / 255
        let b = Double(value & 0xff) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    var argbHex: String {
        #if canImport(AppKit)
        let ns = NSColor(self)
        guard let rgb = ns.usingColorSpace(.sRGB) else { return "ffffffff" }
        let a = Int((rgb.alphaComponent * 255).rounded())
        let r = Int((rgb.redComponent * 255).rounded())
        let g = Int((rgb.greenComponent * 255).rounded())
        let b = Int((rgb.blueComponent * 255).rounded())
        return String(format: "%02x%02x%02x%02x", a, r, g, b)
        #else
        return "ffffffff"
        #endif
    }
}
