import Foundation

/// One Esc-options row MacMinion can show and ask EsoMacMinion to apply via `SetSetting`.
public struct GameSettingsCatalogEntry: Sendable, Equatable, Identifiable, Codable {
    public var id: String { key }
    /// `"SETTING_TYPE_*:SETTING_ID_*"` (symbolic; companion resolves globals).
    public let key: String
    public let system: String
    public let settingId: String
    public let panel: String
    public let controlType: ControlType
    public let label: String
    public let tooltip: String?
    public let header: String?
    /// Symbolic or numeric choice values for finite lists.
    public let validValues: [String]?
    public let valueStringPrefix: String?
    public let valueStrings: [String]?
    public let min: Double?
    public let max: Double?
    public let step: Double?

    public enum ControlType: String, Sendable, Equatable, Codable {
        case checkbox = "CHECKBOX"
        case slider = "SLIDER"
        case finiteList = "FINITE_LIST"
        case color = "COLOR"
    }

    /// Display labels for a finite list, aligned with `choiceValues`.
    public var choiceLabels: [String] {
        if let valueStrings, !valueStrings.isEmpty {
            return valueStrings.map(Self.prettySI)
        }
        guard let validValues else { return [] }
        if let prefix = valueStringPrefix {
            return validValues.map { Self.prettySI(prefix + "_" + $0.uppercased()) }
        }
        return validValues.map(Self.prettyConstant)
    }

    /// Values written into companion requests (symbolic names when known, else the raw token).
    public var choiceValues: [String] {
        validValues ?? []
    }

    private static func prettySI(_ name: String) -> String {
        var s = name
        for prefix in ["SI_INTERFACE_OPTIONS_", "SI_GAMEPLAY_OPTIONS_", "SI_OPTIONS_", "SI_"] {
            if s.hasPrefix(prefix) { s = String(s.dropFirst(prefix.count)); break }
        }
        return prettyConstant(s)
    }

    private static func prettyConstant(_ name: String) -> String {
        name.replacingOccurrences(of: "_", with: " ").lowercased().capitalized
    }
}

/// Esc Settings panels from Gameplay through Accessibility (catalog for Mac UI + companion keys).
public enum GameSettingsCatalog {
    public static let panels = [
        "Gameplay", "Camera", "Interface", "Nameplates", "Social", "Combat", "Accessibility",
    ]

    private static let cached: [GameSettingsCatalogEntry] = {
        let urls = [
            Bundle.kit.url(forResource: "GameSettingsCatalog", withExtension: "json"),
            Bundle.module.url(forResource: "GameSettingsCatalog", withExtension: "json"),
        ]
        for url in urls.compactMap({ $0 }) {
            if let data = try? Data(contentsOf: url),
               let rows = try? JSONDecoder().decode([GameSettingsCatalogEntry].self, from: data) {
                return rows
            }
        }
        return []
    }()

    public static var all: [GameSettingsCatalogEntry] { cached }

    public static func entries(panel: String) -> [GameSettingsCatalogEntry] {
        cached.filter { $0.panel == panel }
    }

    public static func entry(key: String) -> GameSettingsCatalogEntry? {
        cached.first { $0.key == key }
    }

    /// Keys the companion should sample with `GetSetting`.
    public static var keys: [String] { cached.map(\.key) }
}

/// Desired Gameplay→Accessibility values MacMinion writes into companion requests.
public struct GameSettingsDesired: Sendable, Equatable {
    /// Shared map applied on every character login.
    public var account: [String: String]
    /// Per-character overrides; missing keys fall back to `account`.
    public var characters: [String: [String: String]]

    public init(account: [String: String] = [:], characters: [String: [String: String]] = [:]) {
        self.account = account
        self.characters = characters
    }

    /// Effective desired value for a character: per-char overlay, else account.
    public func value(key: String, characterID: String?) -> String? {
        if let characterID, let own = characters[characterID]?[key] { return own }
        return account[key]
    }

    /// Set under All characters: write account and strip that key from every character table.
    public mutating func setAccount(_ key: String, value: String) {
        account[key] = value
        for id in Array(characters.keys) {
            characters[id]?[key] = nil
            if characters[id]?.isEmpty == true { characters[id] = nil }
        }
    }

    /// Set for one character only; leaves account alone.
    public mutating func setCharacter(_ id: String, key: String, value: String) {
        var map = characters[id] ?? [:]
        map[key] = value
        characters[id] = map
    }

    /// Switch the whole page to All characters: drop every per-character override.
    public mutating func clearAllCharacterOverrides() {
        characters = [:]
    }

    /// Merge for companion apply: account then character overlay.
    public func merged(for characterID: String) -> [String: String] {
        var out = account
        if let own = characters[characterID] {
            for (k, v) in own { out[k] = v }
        }
        return out
    }
}
