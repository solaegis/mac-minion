import Foundation
import MacMinionKit
import Observation

extension GameFolderModel {
    /// Files vs Esc Settings (Gameplay→Accessibility via the companion).
    enum GameSettingsMode: String, CaseIterable, Identifiable {
        case files, escOptions
        var id: String { rawValue }
        var title: String {
            switch self {
            case .files: String(localized: "Files")
            case .escOptions: String(localized: "Esc Settings")
            }
        }
    }

    /// All characters vs one companion roster character.
    enum EscSettingsScope: Hashable {
        case allCharacters
        case character(String)
    }

    // MARK: Esc Settings (Gameplay→Accessibility)

    /// Roster characters for the Esc Settings scope picker (id → display name).
    var escSettingsCharacters: [(id: String, name: String)] {
        let roster = app.companionSnapshot?.characters ?? [:]
        return roster.keys.sorted().compactMap { id in
            guard let c = roster[id] else { return nil }
            return (id, c.name)
        }
    }

    var hasAccountSettingsAddon: Bool {
        app.installed.contains { addon in
            addon.record.dirs.contains { $0.caseInsensitiveCompare("AccountSettings") == .orderedSame }
        }
    }

    var escSettingsEdits: Int {
        guard escSettingsLoaded else { return 0 }
        let baseline = app.companionSnapshot?.gameSettingsDesired ?? GameSettingsDesired()
        guard escSettingsDraft != baseline else { return 0 }
        var keys = Set(escSettingsDraft.account.keys).union(baseline.account.keys)
        for map in escSettingsDraft.characters.values { keys.formUnion(map.keys) }
        for map in baseline.characters.values { keys.formUnion(map.keys) }
        return keys.filter { key in
            escSettingsDraft.account[key] != baseline.account[key]
                || characterValues(escSettingsDraft, key: key) != characterValues(baseline, key: key)
        }.count
    }

    private func characterValues(_ desired: GameSettingsDesired, key: String) -> [String: String] {
        var out: [String: String] = [:]
        for (id, map) in desired.characters {
            if let value = map[key] { out[id] = value }
        }
        return out
    }

    func loadEscSettings() {
        let desired = app.companionSnapshot?.gameSettingsDesired ?? GameSettingsDesired()
        escSettingsDraft = desired
        escSettingsLoaded = true
        if case .character(let id) = escSettingsScope, !escSettingsCharacters.contains(where: { $0.id == id }) {
            escSettingsScope = .allCharacters
        }
    }

    func revertEscSettings() {
        loadEscSettings()
    }

    /// Display / draft value for a catalog key under the active scope.
    func escSettingValue(_ key: String) -> String? {
        switch escSettingsScope {
        case .allCharacters:
            return escSettingsDraft.account[key]
                ?? observedEscValue(key, characterID: nil)
        case .character(let id):
            return escSettingsDraft.value(key: key, characterID: id)
                ?? observedEscValue(key, characterID: id)
        }
    }

    /// Whether this key has a per-character override for anyone (badge when viewing All).
    func escSettingDiverges(_ key: String) -> Bool {
        escSettingsDraft.characters.values.contains { $0[key] != nil }
            || (app.companionSnapshot?.gameSettingsDesired.characters.values.contains { $0[key] != nil } ?? false)
    }

    private func observedEscValue(_ key: String, characterID: String?) -> String? {
        let observed = app.companionSnapshot?.gameSettingsObserved
        if let characterID {
            return observed?.characters[characterID]?.values[key]
        }
        // All characters: prefer a single shared observed value when every sampled character agrees.
        let maps = observed?.characters.values.map(\.values) ?? []
        guard let first = maps.first?[key] else { return nil }
        return maps.allSatisfy { $0[key] == first } ? first : nil
    }

    func setEscSetting(_ key: String, to value: String) {
        let before = escSettingsDraft
        switch escSettingsScope {
        case .allCharacters:
            escSettingsDraft.setAccount(key, value: value)
        case .character(let id):
            escSettingsDraft.setCharacter(id, key: key, value: value)
        }
        registerEscUndo(before: before)
    }

    /// Switch scope to All characters and optionally wipe every per-character override.
    func setEscSettingsScope(_ scope: EscSettingsScope, clearCharacterOverrides: Bool = false) {
        let before = escSettingsDraft
        escSettingsScope = scope
        if case .allCharacters = scope, clearCharacterOverrides {
            escSettingsDraft.clearAllCharacterOverrides()
            registerEscUndo(before: before)
        }
    }

    private func registerEscUndo(before: GameSettingsDesired) {
        let after = escSettingsDraft
        guard before != after else { return }
        app.registerUndo(String(localized: "Edit Esc Settings")) { app in
            let model = app.gameFolder
            model.escSettingsDraft = before
            model.registerEscUndo(before: after)
        }
    }

    func saveEscSettings() async {
        message = nil
        errorMessage = nil
        guard !app.gameIsRunning else {
            errorMessage = String(localized: "Quit Elder Scrolls Online before saving Esc Settings.")
            return
        }
        let folder = app.gameFolderURL.appending(path: "SavedVariables")
        do {
            let written = try CompanionRequests.writeGameSettings(escSettingsDraft, savedVariables: folder)
            if written {
                message = String(localized: "Esc Settings will apply the next time each character logs in.")
            } else {
                message = String(localized: "Esc Settings were already up to date.")
            }
            await scan()
            await load()
            loadEscSettings()
        } catch {
            errorMessage = (error as? SavedVariablesWrite.Refusal)?.description ?? error.localizedDescription
        }
    }
}
