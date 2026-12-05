import Foundation
import Testing
@testable import MacMinionKit

@Test func gameSettingsCatalogLoadsPanels() {
    let all = GameSettingsCatalog.all
    #expect(all.count >= 100)
    #expect(Set(all.map(\.panel)).isSuperset(of: Set(GameSettingsCatalog.panels)))
    #expect(all.contains { $0.key.contains("HIDE_MOUNT_INVENTORY_UPGRADE") })
    #expect(all.contains { $0.panel == "Nameplates" && $0.controlType == .checkbox })
}

@Test func gameSettingsDesiredAccountClearsCharacterOverrides() {
    var desired = GameSettingsDesired(
        account: ["SETTING_TYPE_IN_WORLD:A": "1"],
        characters: [
            "1": ["SETTING_TYPE_IN_WORLD:A": "0", "SETTING_TYPE_IN_WORLD:B": "1"],
            "2": ["SETTING_TYPE_IN_WORLD:A": "0"],
        ]
    )
    desired.setAccount("SETTING_TYPE_IN_WORLD:A", value: "1")
    #expect(desired.account["SETTING_TYPE_IN_WORLD:A"] == "1")
    #expect(desired.characters["1"]?["SETTING_TYPE_IN_WORLD:A"] == nil)
    #expect(desired.characters["1"]?["SETTING_TYPE_IN_WORLD:B"] == "1")
    #expect(desired.characters["2"] == nil)

    desired.clearAllCharacterOverrides()
    #expect(desired.characters.isEmpty)
}

@Test func gameSettingsDesiredMergePrefersCharacter() {
    let desired = GameSettingsDesired(
        account: ["a": "1", "b": "1"],
        characters: ["c1": ["a": "0"]]
    )
    #expect(desired.merged(for: "c1") == ["a": "0", "b": "1"])
    #expect(desired.merged(for: "c2") == ["a": "1", "b": "1"])
}

@Test func companionRequestsWritesGameSettings() throws {
    let key = "SETTING_TYPE_IN_WORLD:IN_WORLD_UI_SETTING_HIDE_MOUNT_INVENTORY_UPGRADE"
    let before = Data("""
    EsoMacMinion_Data =
    {
        ["NA Megaserver"] =
        {
            ["@Tester"] =
            {
                ["$AccountWide"] =
                {
                    ["version"] = 1,
                    ["schema"] = 1,
                    ["lookups"] =
                    {
                        ["requests"] =
                        {
                            ["svGlobals"] = { [1] = "WritWorthy", },
                        },
                        ["answers"] = {},
                    },
                },
            },
        },
    }
    """.utf8)
    let desired = GameSettingsDesired(
        account: [key: "1"],
        characters: ["8796": [key: "0"]]
    )
    let after = try #require(CompanionRequests.applyGameSettings(desired, to: before))
    let doc = SVDocument.parse(after)
    let root = try #require(doc.variables.first?.value.table)
    let got = try #require(CompanionRequests.requestedGameSettings(in: root))
    #expect(got.account[key] == "1")
    #expect(got.characters["8796"]?[key] == "0")
    // Other request keys kept.
    #expect(CompanionRequests.requested(in: root) == ["WritWorthy"])
}

@Test func companionRequestsAllCharactersCleansPerCharInApply() throws {
    let key = "SETTING_TYPE_IN_WORLD:IN_WORLD_UI_SETTING_HIDE_MOUNT_INVENTORY_UPGRADE"
    var desired = GameSettingsDesired(
        account: [:],
        characters: ["1": [key: "0"], "2": [key: "1"]]
    )
    desired.setAccount(key, value: "1")
    #expect(desired.characters.isEmpty)
    let before = Data("""
    EsoMacMinion_Data = { ["NA Megaserver"] = { ["@T"] = { ["$AccountWide"] = {
        ["lookups"] = { ["requests"] = {}, ["answers"] = {}, },
    }, }, }, }
    """.utf8)
    let after = try #require(CompanionRequests.applyGameSettings(desired, to: before))
    let root = try #require(SVDocument.parse(after).variables.first?.value.table)
    let got = try #require(CompanionRequests.requestedGameSettings(in: root))
    #expect(got.account[key] == "1")
    #expect(got.characters.isEmpty)
}
