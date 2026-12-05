import Foundation

/// What MacMinion asks ESO Mac Minion to look up at the next login: `lookups.requests` inside each
/// `$AccountWide` table of `EsoMacMinion_Data`. Only that entry is rewritten; every other byte of the
/// file stays as the game wrote it. Write only while ESO is closed: the game rewrites the file on save.
public enum CompanionRequests {
    /// Name ID kinds the companion answers (`kind:id` in `lookups.answers`).
    public static let nameKinds = ["item", "quest", "zone", "set", "collectible", "achievement", "ability", "cp"]

    /// Cap per kind so the companion queue stays bounded.
    public static let nameIDCap = 200

    /// The `svGlobals` request: every SavedVariables global the installed manifests declare, sorted,
    /// without the companion's own variable.
    public static func svGlobals(from declarations: [String: [String]]) -> [String] {
        Array(Set(declarations.values.flatMap { $0 }).subtracting([CompanionData.variable])).sorted()
    }

    /// Candidate LibAddonMenu panel globals: folder name, `FolderPanel`, plus our own panel id.
    public static func lamPanels(from folders: [String]) -> [String] {
        var names = Set<String>(["EsoMacMinionPanel"])
        for folder in folders where !CompanionData.isCompanionFolder(folder) {
            names.insert(folder)
            names.insert(folder + "Panel")
        }
        return names.sorted()
    }

    /// IDs from SavedVariables references that libraries / answers don't already name. With no references
    /// yet (the first read after launch) it returns no kinds, so `write` keeps the lists already in the file.
    /// `listed` adds IDs from lists AI read the kind of (S-077), like ability IDs no key name gives away.
    public static func unmetNameIDs(references: SVReferenceIndex?, names: SVNameIndex?,
                                    answers: [String: CompanionAnswer] = [:], listed: [String: Set<Int>] = [:]) -> [String: [Int]] {
        guard let references else { return [:] }
        var sets: [String: Set<Int>] = Dictionary(uniqueKeysWithValues: nameKinds.map { ($0, []) })
        for (kind, ids) in listed where nameKinds.contains(kind) {
            for id in ids where answers["\(kind):\(id)"] == nil && !named(kind: kind, id: id, names: names) { sets[kind, default: []].insert(id) }
        }
        for target in references.hits.keys {
            let kind = target.kind.rawValue
            guard nameKinds.contains(kind), let id = Int(target.id) else { continue }
            // Answered at all, named or missing: asking again would get the same answer.
            if answers["\(kind):\(id)"] != nil { continue }
            if named(kind: kind, id: id, names: names) { continue }
            sets[kind, default: []].insert(id)
        }
        return Dictionary(uniqueKeysWithValues: nameKinds.map { kind in
            (kind, Array(sets[kind, default: []].sorted().prefix(nameIDCap)))
        })
    }

    private static func named(kind: String, id: Int, names: SVNameIndex?) -> Bool {
        guard let names else { return false }
        switch kind {
        case "zone": return names.zones[id] != nil
        case "quest": return names.quests[id] != nil
        case "set": return names.sets[id] != nil
        case "item": return names.itemSets[id] != nil
        default: return false
        }
    }

    /// Paths `apply` / `write` are allowed to change under `EsoMacMinion_Data`.
    public static let allowedWritePaths: Set<LuaCompare.AllowedPath> = [
        .companionRequests,
        .companionLookups,
    ]

    /// Writes `lookups.requests.gameSettings` (account + per-character maps) in every `$AccountWide` table.
    /// Other request keys are kept. Returns true when the file changed.
    @discardableResult
    public static func writeGameSettings(_ desired: GameSettingsDesired, savedVariables folder: URL) throws -> Bool {
        let fm = FileManager.default
        guard let url = CompanionData.fileNames.map({ folder.appending(path: $0) }).first(where: { fm.fileExists(atPath: $0.path) })
        else { return false }
        let stamp = try SavedVariablesWrite.Stamp.read(url: url)
        guard let root = SVDocument.parse(stamp.data).variables.first(where: { $0.key == .string(CompanionData.variable) })?.value.table
        else { return false }
        let current = requestedGameSettings(in: root) ?? GameSettingsDesired()
        guard current != desired else { return false }
        guard let updated = applyGameSettings(desired, to: stamp.data) else {
            throw SavedVariablesWrite.Refusal.unintendedChanges
        }
        guard updated != stamp.data else { return false }
        try SavedVariablesWrite.write(updated, to: url, previouslyRead: stamp, allowed: allowedWritePaths)
        return true
    }

    /// The file's bytes with `requests.gameSettings` set; other request keys kept.
    public static func applyGameSettings(_ desired: GameSettingsDesired, to data: Data) -> Data? {
        let doc = SVDocument.parse(data)
        guard doc.error == nil,
              let root = doc.variables.first(where: { $0.key == .string(CompanionData.variable) })?.value.table else { return nil }
        var edits: [(range: Range<Int>, text: String)] = []
        for profile in root.entries {
            for account in profile.value.table?.entries ?? [] {
                guard let wide = account.value.table?.entries.first(where: { $0.key == .string("$AccountWide") })?.value.table else { continue }
                let lookupsEntry = wide.entries.first { $0.key == .string("lookups") }
                if let lookups = lookupsEntry?.value.table {
                    if let requestsEntry = lookups.entries.first(where: { $0.key == .string("requests") }) {
                        let kept = (requestsEntry.value.table?.entries ?? []).filter {
                            guard case .string(let name) = $0.key else { return true }
                            return name != "gameSettings"
                        }
                        let body = gameSettingsRequestTable(desired)
                        var parts = kept.map { "\(key($0.key)) = \(value($0.value))" }
                        parts.append(body)
                        edits.append((requestsEntry.span, "[\"requests\"] = { " + parts.joined(separator: ", ") + ", }"))
                    } else {
                        let at = lookups.span.lowerBound + 1
                        edits.append((at..<at, "\n[\"requests\"] = { \(gameSettingsRequestTable(desired)), },"))
                    }
                } else if lookupsEntry == nil {
                    let at = wide.span.lowerBound + 1
                    edits.append((at..<at, "\n[\"lookups\"] = { [\"requests\"] = { \(gameSettingsRequestTable(desired)), }, [\"answers\"] = {}, },"))
                }
            }
        }
        guard !edits.isEmpty else { return nil }
        var bytes = [UInt8](data)
        for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            bytes.replaceSubrange(edit.range, with: Array(edit.text.utf8))
        }
        let updated = Data(bytes)
        let after = SVDocument.parse(updated)
        guard after.error == nil,
              LuaCompare.onlyAllowedPathsDiffer(old: doc, new: after, allowed: allowedWritePaths) else { return nil }
        return updated
    }

    /// Desired game settings as stored in every `$AccountWide` requests table, or nil when blocks disagree.
    public static func requestedGameSettings(in root: LuaTable) -> GameSettingsDesired? {
        var found: GameSettingsDesired?
        for profile in root.entries {
            for account in profile.value.table?.entries ?? [] {
                guard let wide = account.value.table?.entries.first(where: { $0.key == .string("$AccountWide") })?.value.table else { continue }
                let table = wide["lookups"]?.table?["requests"]?.table?["gameSettings"]?.table
                let desired = parseDesired(table)
                if let found, found != desired { return nil }
                found = desired
            }
        }
        return found
    }

    private static func parseDesired(_ table: LuaTable?) -> GameSettingsDesired {
        guard let table else { return GameSettingsDesired() }
        var desired = GameSettingsDesired()
        for entry in table["account"]?.table?.entries ?? [] {
            guard case .string(let k) = entry.key, let v = entry.value.string ?? textValue(entry.value) else { continue }
            desired.account[k] = v
        }
        for entry in table["characters"]?.table?.entries ?? [] {
            guard case .string(let id) = entry.key, let map = entry.value.table else { continue }
            var values: [String: String] = [:]
            for row in map.entries {
                guard case .string(let k) = row.key, let v = row.value.string ?? textValue(row.value) else { continue }
                values[k] = v
            }
            if !values.isEmpty { desired.characters[id] = values }
        }
        return desired
    }

    private static func textValue(_ value: LuaValue) -> String? {
        switch value {
        case .string(let s): return s
        case .integer(let n): return String(n)
        case .number(let d): return String(d)
        case .bool(let b): return b ? "1" : "0"
        default: return nil
        }
    }

    private static func gameSettingsRequestTable(_ desired: GameSettingsDesired) -> String {
        var parts = ["[\"account\"] = " + stringMap(desired.account)]
        var charParts: [String] = []
        for id in desired.characters.keys.sorted() {
            charParts.append("[\(quote(id))] = " + stringMap(desired.characters[id] ?? [:]))
        }
        parts.append("[\"characters\"] = " + (charParts.isEmpty ? "{}" : "{ " + charParts.joined(separator: ", ") + ", }"))
        return "[\"gameSettings\"] = { " + parts.joined(separator: ", ") + ", }"
    }

    private static func stringMap(_ map: [String: String]) -> String {
        let parts = map.keys.sorted().map { "[\(quote($0))] = \(quote(map[$0] ?? ""))" }
        return parts.isEmpty ? "{}" : "{ " + parts.joined(separator: ", ") + ", }"
    }

    /// Keys rewritten this write: always svGlobals; lamPanels only when the caller passes them; name kinds only when present in `nameIDs`.
    private static func rewrittenRequestKeys(nameIDs: [String: [Int]], rewritePanels: Bool) -> Set<String> {
        var keys = Set(["svGlobals"]).union(nameIDs.keys)
        if rewritePanels { keys.insert("lamPanels") }
        return keys
    }

    /// The file's bytes with request lists set in every `$AccountWide` table; other request keys kept.
    /// Pass `lamPanels` only when that list should be rewritten; omit it to leave existing panels alone.
    public static func apply(svGlobals: [String], lamPanels: [String]? = nil,
                             nameIDs: [String: [Int]] = [:], to data: Data) -> Data? {
        let doc = SVDocument.parse(data)
        guard doc.error == nil,
              let root = doc.variables.first(where: { $0.key == .string(CompanionData.variable) })?.value.table else { return nil }
        let rewriting = rewrittenRequestKeys(nameIDs: nameIDs, rewritePanels: lamPanels != nil)
        var edits: [(range: Range<Int>, text: String)] = []
        for profile in root.entries {
            for account in profile.value.table?.entries ?? [] {
                guard let wide = account.value.table?.entries.first(where: { $0.key == .string("$AccountWide") })?.value.table else { continue }
                let lookupsEntry = wide.entries.first { $0.key == .string("lookups") }
                if let lookups = lookupsEntry?.value.table {
                    if let requestsEntry = lookups.entries.first(where: { $0.key == .string("requests") }) {
                        let kept = (requestsEntry.value.table?.entries ?? []).filter {
                            guard case .string(let name) = $0.key else { return true }
                            return !rewriting.contains(name)
                        }
                        edits.append((requestsEntry.span, "[\"requests\"] = " + requestsTable(svGlobals: svGlobals, lamPanels: lamPanels,
                                                                                              nameIDs: nameIDs, keeping: kept)))
                    } else {
                        let at = lookups.span.lowerBound + 1 // just inside `{`
                        edits.append((at..<at, "\n[\"requests\"] = " + requestsTable(svGlobals: svGlobals, lamPanels: lamPanels,
                                                                                    nameIDs: nameIDs, keeping: []) + ","))
                    }
                } else if lookupsEntry == nil {
                    let at = wide.span.lowerBound + 1
                    edits.append((at..<at, "\n[\"lookups\"] = { [\"requests\"] = " + requestsTable(svGlobals: svGlobals, lamPanels: lamPanels,
                                                                                                  nameIDs: nameIDs, keeping: [])
                                  + ", [\"answers\"] = {}, },"))
                }
            }
        }
        guard !edits.isEmpty else { return nil }
        var bytes = [UInt8](data)
        for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            bytes.replaceSubrange(edit.range, with: Array(edit.text.utf8))
        }
        let updated = Data(bytes)
        let after = SVDocument.parse(updated)
        guard after.error == nil,
              LuaCompare.onlyAllowedPathsDiffer(old: doc, new: after, allowed: allowedWritePaths) else { return nil }
        return updated
    }

    /// Sets the request lists in the companion's SavedVariables file. Returns true when written.
    /// Throws when a change was needed but the safety checks refused the edit.
    @discardableResult
    public static func write(svGlobals: [String], lamPanels: [String]? = nil, nameIDs: [String: [Int]] = [:],
                             savedVariables folder: URL) throws -> Bool {
        let fm = FileManager.default
        guard let url = CompanionData.fileNames.map({ folder.appending(path: $0) }).first(where: { fm.fileExists(atPath: $0.path) })
        else { return false }
        let stamp = try SavedVariablesWrite.Stamp.read(url: url)
        guard let root = SVDocument.parse(stamp.data).variables.first(where: { $0.key == .string(CompanionData.variable) })?.value.table else { return false }
        let sameGlobals = requested(in: root) == svGlobals
        let samePanels = lamPanels.map { requestedLamPanels(in: root) == $0 } ?? true
        // Only kinds in `nameIDs` are rewritten; the others stay as they are.
        let sameNames = nameIDs.allSatisfy { requestedInts(in: root, key: $0.key) == $0.value }
        guard !(sameGlobals && samePanels && sameNames) else { return false }
        guard let updated = apply(svGlobals: svGlobals, lamPanels: lamPanels, nameIDs: nameIDs, to: stamp.data) else {
            throw SavedVariablesWrite.Refusal.unintendedChanges
        }
        guard updated != stamp.data else { return false }
        try SavedVariablesWrite.write(updated, to: url, previouslyRead: stamp, allowed: allowedWritePaths)
        return true
    }

    /// The `svGlobals` list as it stands in every `$AccountWide` table, or nil when the tables disagree.
    static func requested(in root: LuaTable) -> [String]? {
        requestedList(in: root, key: "svGlobals")
    }

    static func requestedLamPanels(in root: LuaTable) -> [String]? {
        requestedList(in: root, key: "lamPanels")
    }

    private static func requestedList(in root: LuaTable, key: String) -> [String]? {
        var found: [String]?
        for profile in root.entries {
            for account in profile.value.table?.entries ?? [] {
                guard let wide = account.value.table?.entries.first(where: { $0.key == .string("$AccountWide") })?.value.table else { continue }
                let list = (wide["lookups"]?.table?["requests"]?.table?[key]?.table?.entries ?? []).compactMap(\.value.string)
                if let found, found != list { return nil }
                found = list
            }
        }
        return found
    }

    private static func requestedInts(in root: LuaTable, key: String) -> [Int]? {
        var found: [Int]?
        for profile in root.entries {
            for account in profile.value.table?.entries ?? [] {
                guard let wide = account.value.table?.entries.first(where: { $0.key == .string("$AccountWide") })?.value.table else { continue }
                let list = (wide["lookups"]?.table?["requests"]?.table?[key]?.table?.entries ?? []).compactMap { entry -> Int? in
                    switch entry.value {
                    case .integer(let n): return Int(n)
                    case .number(let d): return Int(d)
                    case .string(let s): return Int(s)
                    default: return nil
                    }
                }
                if let found, found != list { return nil }
                found = list
            }
        }
        return found
    }

    // MARK: Lua text

    static func requestsTable(svGlobals: [String], lamPanels: [String]?, nameIDs: [String: [Int]],
                              keeping kept: [LuaEntry]) -> String {
        var parts = kept.map { "\(key($0.key)) = \(value($0.value))" }
        parts.append(stringList("svGlobals", svGlobals))
        if let lamPanels { parts.append(stringList("lamPanels", lamPanels)) }
        for kind in nameKinds where nameIDs[kind] != nil {
            parts.append(intList(kind, nameIDs[kind] ?? []))
        }
        return "{ " + parts.joined(separator: ", ") + ", }"
    }

    private static func stringList(_ name: String, _ values: [String]) -> String {
        let list = values.enumerated().map { "[\($0.offset + 1)] = \(quote($0.element))" }
        return "[\"\(name)\"] = { " + list.joined(separator: ", ") + (list.isEmpty ? "}" : ", }")
    }

    private static func intList(_ name: String, _ values: [Int]) -> String {
        let list = values.enumerated().map { "[\($0.offset + 1)] = \($0.element)" }
        return "[\"\(name)\"] = { " + list.joined(separator: ", ") + (list.isEmpty ? "}" : ", }")
    }

    static func key(_ key: LuaKey) -> String {
        switch key {
        case .string(let s): "[\(quote(s))]"
        case .integer(let n): "[\(n)]"
        case .number(let d): "[\(number(d))]"
        case .bool(let b): b ? "[true]" : "[false]"
        }
    }

    static func value(_ value: LuaValue) -> String {
        switch value {
        case .string(let s): return quote(s)
        case .integer(let n): return String(n)
        case .number(let d): return number(d)
        case .bool(let b): return b ? "true" : "false"
        case .nil: return "nil"
        case .table(let t):
            let inner = t.entries.map { "\(key($0.key)) = \(self.value($0.value))" }
            return inner.isEmpty ? "{}" : "{ " + inner.joined(separator: ", ") + ", }"
        }
    }

    static func number(_ d: Double) -> String {
        if d.isInfinite { return d > 0 ? "math.huge" : "-math.huge" }
        return String(d)
    }

    static func quote(_ s: String) -> String {
        var out = "\""
        for c in s.unicodeScalars {
            switch c {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.unicodeScalars.append(c)
            }
        }
        return out + "\""
    }
}
