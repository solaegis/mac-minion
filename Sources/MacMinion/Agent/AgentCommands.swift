import Foundation
import MacMinionKit

/// Everything an agent can do in macminion. Add a command here and the CLI,
/// `help`, and the MCP tools all get it. Each `run` is on the main actor
/// with the app's model, like a button in the window, and calls the same model code.
/// Addons are named by their ESOUI id (the number in esoui.com/downloads/info<id>).
enum AgentCommands {
    static let all: [AgentCommand] = [
        AgentCommand(name: "status", summary: "Show the AddOns folder, catalog, and counts of installed addons and updates.",
                     example: "macminion status --json", readOnly: true) { _, model in
            let out: JSONObject = ["running": true, "page": model.sidebar?.rawValue ?? "none", "addonsFolder": model.addonsFolder.path,
             "catalog": model.catalog.count, "catalogUpdated": model.catalogDate.map(JSON.date) ?? NSNull(),
             "installed": model.installed.count, "updates": model.updates.count,
             "ignored": model.installed.filter(\.record.ignored).count, "notOnESOUI": model.unmatched.count,
             "companionInstalled": model.companionInstalled,
             "companionWritten": model.companionSnapshot?.written.map(JSON.date) ?? NSNull(),
             "updating": model.batch != nil, "ai": model.prefs.aiProvider.rawValue,
             "autoUpdate": model.prefs.autoUpdate, "ready": model.isReady,
             "problem": (model.scanError ?? model.refreshError).map { $0 as Any } ?? NSNull()]
            return out
        },
        AgentCommand(name: "addons list", summary: "List installed addons, by name.",
                     params: [.init(name: "status", help: "only this status: update, uptodate, ignored, unknown"),
                              .init(name: "search", help: "only names or authors containing this text"),
                              .init(name: "category", kind: .integer, help: "only this category id and those under it"),
                              .init(name: "rating", help: "only: up, down, or unrated"),
                              .init(name: "limit", kind: .integer, help: "at most this many (default 100)"),
                              .init(name: "offset", kind: .integer, help: "skip this many, for the next page")],
                     example: "macminion addons list --status update --json", readOnly: true) { args, model in
            var list = model.installed
            if let wanted = args.string("status") {
                guard let status = statusNames[wanted] else {
                    throw AgentError.usage("no status \"\(wanted)\". Use one of: \(statusNames.keys.sorted().joined(separator: ", "))")
                }
                list = list.filter { $0.status == status }
            }
            if let text = args.string("search") {
                list = list.filter { $0.catalog.name.localizedStandardContains(text) || $0.catalog.author.localizedStandardContains(text) }
            }
            if args.string("category") != nil {
                let ids = AddonCategory.descendants(of: try args.int("category", default: 0), in: model.categories)
                list = list.filter { ids.contains($0.catalog.categoryID) }
            }
            if let rating = args.string("rating") {
                let filter = try ratingFilter(rating)
                list = list.filter { filter.matches(model.rating($0.id)) }
            }
            return try page(list.map(json), args, key: "addons", defaultLimit: 100)
        },
        AgentCommand(name: "addons show", summary: "Show one installed or catalog addon, with its changelog since the installed version.",
                     params: [.init(name: "id", required: true, positional: true, help: "the ESOUI id"),
                              .init(name: "changelog", kind: .boolean, help: "include the changelog text")],
                     example: "macminion addons show 7 --changelog --json", readOnly: true) { args, model in
            let addon = try catalogAddon(args, model)
            var out = json(addon, model.installed(addon.id))
            if try args.bool("changelog") == true {
                let info = try await model.loadDetails(addon.id)
                out["changelog"] = ChangelogText.since(model.installed(addon.id)?.installedVersion,
                                                       in: BBCode.plainText(info.changelog), limit: 20_000).text
            }
            return out
        },
        AgentCommand(name: "folders list", summary: "List folders in AddOns that no ESOUI entry lists (your own or hand-copied addons).",
                     example: "macminion folders list --json", readOnly: true) { _, model in
            let rows: [JSONObject] = model.unmatched.map { f in
                ["folder": f.folder, "title": f.title, "version": f.manifest?.version ?? NSNull(), "author": f.manifest?.author ?? NSNull()]
            }
            return ["folders": rows, "total": rows.count]
        },
        AgentCommand(name: "catalog search", summary: "Search the ESOUI catalog by name or author, like Find More: installed addons are left out unless --installed.",
                     params: [.init(name: "query", positional: true, help: "text to find; leave out to browse"),
                              .init(name: "category", kind: .integer, help: "only this category id (see `macminion categories list`)"),
                              .init(name: "sort", help: "downloads, monthly, favorites, newest, or name (default downloads)"),
                              .init(name: "installed", kind: .boolean, help: "include installed addons (Find More leaves them out)"),
                              .init(name: "updated", help: "only updated within: week, month, quarter, or year"),
                              .init(name: "compatible", kind: .boolean, help: "only addons that list the current game version"),
                              .init(name: "no-libraries", kind: .boolean, help: "leave libraries out"),
                              .init(name: "rating", help: "only: up, down, unrated, or not-down"),
                              .init(name: "limit", kind: .integer, help: "at most this many (default 25)"),
                              .init(name: "offset", kind: .integer, help: "skip this many, for the next page")],
                     example: "macminion catalog search \"master merchant\" --limit 5 --json", readOnly: true) { args, model in
            let saved = (model.search, model.findMoreFilter, model.sort)
            defer { (model.search, model.findMoreFilter, model.sort) = saved }
            model.findMoreFilter = BrowseFilter()
            if let updated = args.string("updated") {
                guard let recency = Recency(rawValue: updated) else { throw AgentError.usage("--updated must be week, month, quarter, or year") }
                model.findMoreFilter.recency = recency
            }
            model.findMoreFilter.compatibleOnly = try args.bool("compatible") == true
            model.findMoreFilter.hideLibraries = try args.bool("no-libraries") == true
            if let rating = args.string("rating") { model.findMoreFilter.rating = try ratingFilter(rating) }
            model.search = args.string("query") ?? ""
            model.category = try args.string("category").map { _ in try args.int("category", default: 0) }
            if let sort = args.string("sort") {
                guard let value = CatalogSort(rawValue: sort) else {
                    throw AgentError.usage("no sort \"\(sort)\". Use downloads, monthly, favorites, newest, or name")
                }
                model.sort = value
            }
            let results: [JSONObject] = model.catalogResults(includeInstalled: try args.bool("installed") == true)
                .map { addon in json(addon, model.installed(addon.id)) }
            return try page(results, args, key: "addons", defaultLimit: 25)
        },
        AgentCommand(name: "categories list", summary: "List ESOUI categories and their ids.",
                     example: "macminion categories list --json", readOnly: true) { _, model in
            let rows: [JSONObject] = model.categories.sorted { $0.title < $1.title }.map { c in
                ["id": c.id, "title": c.title, "files": c.fileCount]
            }
            return ["categories": rows]
        },
        AgentCommand(name: "history list", summary: "List recent installs, updates, and removals, newest first.",
                     params: [.init(name: "limit", kind: .integer, help: "at most this many (default 20)"),
                              .init(name: "offset", kind: .integer, help: "skip this many, for the next page")],
                     example: "macminion history list --limit 10 --json", readOnly: true) { args, model in
            let events = model.history.map { e -> JSONObject in
                ["date": JSON.date(e.date), "kind": e.kind.rawValue, "name": e.name, "id": e.addonID.map { $0 as Any } ?? NSNull(),
                 "version": e.version ?? NSNull(), "previousVersion": e.previousVersion ?? NSNull(), "byMinion": e.fromMinion]
            }
            return try page(events, args, key: "events", defaultLimit: 20)
        },
        AgentCommand(name: "refresh", summary: "Download the ESOUI catalog again and rescan AddOns.",
                     example: "macminion refresh --json") { _, model in
            await model.refresh()
            if let error = model.refreshError { throw AgentError.invalid("couldn't refresh the catalog: \(error)") }
            return ["catalog": model.catalog.count, "installed": model.installed.count, "updates": model.updates.count]
        },
        AgentCommand(name: "addons install", summary: "Install an addon, or update or reinstall one. --version installs an archived release and pins it.",
                     params: [.init(name: "id", required: true, positional: true, help: "the ESOUI id"),
                              .init(name: "version", help: "a version from `macminion addons versions <id>`; older ones are pinned")],
                     example: "macminion addons install 57 --version 3.16.4 --yes --json", destructive: true) { args, model in
            let addon = try catalogAddon(args, model)
            var archived: ArchivedVersion?
            if let wanted = args.string("version") {
                let list = try await model.loadVersions(addon.id)
                guard let match = list.first(where: { VersionText.same($0.version, wanted) }) else {
                    throw AgentError.notFound("\(addon.name) has no version \(wanted) on ESOUI. Run `macminion addons versions \(addon.id)`")
                }
                archived = match
            }
            guard args.confirmed else {
                return ["installed": false, "wouldInstall": addon.name, "id": addon.id,
                        "version": archived?.version ?? addon.version, "hint": "add --yes to install"]
            }
            await model.install(addon.id, version: archived)
            if let error = model.errors[addon.id] { throw AgentError.invalid("\(addon.name): \(error)") }
            return json(addon, model.installed(addon.id))
        },
        AgentCommand(name: "addons versions", summary: "List the releases ESOUI still has for an addon, newest first.",
                     params: [.init(name: "id", required: true, positional: true, help: "the ESOUI id")],
                     example: "macminion addons versions 57 --json", readOnly: true) { args, model in
            let addon = try catalogAddon(args, model)
            let list = try await model.loadVersions(addon.id)
            let installedVersion = model.installed(addon.id)?.installedVersion
            let rows: [JSONObject] = list.map { v in
                ["version": v.version, "date": v.date, "size": v.size, "latest": VersionText.same(v.version, addon.version),
                 "installed": installedVersion.map { VersionText.same($0, v.version) } ?? false]
            }
            return ["id": addon.id, "name": addon.name, "versions": rows]
        },
        AgentCommand(name: "addons rate", summary: "Thumbs up or down on an addon. Down keeps it out of suggestions and searches; both steer the AI.",
                     params: [.init(name: "id", required: true, positional: true, help: "the ESOUI id"),
                              .init(name: "rating", required: true, positional: true, help: "up, down, or none")],
                     example: "macminion addons rate 1812 down --json") { args, model in
            let addon = try catalogAddon(args, model)
            let raw = try args.required("rating")
            guard raw == "none" || Rating(rawValue: raw) != nil else { throw AgentError.usage("rating must be up, down, or none, not \"\(raw)\"") }
            model.setRating(addon.id, Rating(rawValue: raw))
            return ["id": addon.id, "name": addon.name, "rating": raw]
        },
        AgentCommand(name: "catalog ask", summary: "Ask the AI provider to find catalog addons for a request in plain words.",
                     params: [.init(name: "query", required: true, positional: true, help: "what you want, in your own words")],
                     example: "macminion catalog ask \"track my crafting writs\" --json") { args, model in
            await model.aiSearch(try args.required("query"))
            if let error = model.searchError { throw AgentError.invalid(error) }
            let rows: [JSONObject] = model.searchResults.map { r in
                var row = json(r.addon, model.installed(r.addon.id))
                row["reason"] = r.reason
                return row
            }
            return ["query": model.searchedFor ?? "", "results": rows, "by": model.aiSource]
        },
        AgentCommand(name: "libraries missing", summary: "List libraries installed addons ask for that aren't installed. Optional ones with a thumbs down are left out.",
                     example: "macminion libraries missing --json", readOnly: true) { _, model in
            let rows: [JSONObject] = model.missingLibraries.map { l in
                var row = json(l.addon)
                row["folder"] = l.folder
                row["required"] = l.required
                row["wantedBy"] = l.wantedBy
                return row
            }
            return ["libraries": rows, "required": model.missingLibraries.filter(\.required).count,
                    "hiddenByThumbsDown": model.allMissingLibraries.count - model.missingLibraries.count]
        },
        AgentCommand(name: "libraries install", summary: "Install the missing libraries installed addons ask for.",
                     params: [.init(name: "required", kind: .boolean, help: "only the required ones")],
                     example: "macminion libraries install --required --yes --json", destructive: true) { args, model in
            let list = try args.bool("required") == true ? model.missingLibraries.filter(\.required) : model.missingLibraries
            guard args.confirmed else {
                return ["installed": false, "wouldInstall": list.map(\.addon.name), "total": list.count,
                        "hint": "add --yes to install"]
            }
            await model.installLibraries(list)
            let failed = list.compactMap { l in model.errors[l.addon.id].map { ["name": l.addon.name, "error": $0] } }
            return ["installed": list.count - failed.count, "failed": failed, "remaining": model.missingLibraries.count]
        },
        AgentCommand(name: "backups list", summary: "List backups in Minion's folder and format, newest first.",
                     example: "macminion backups list --json", readOnly: true) { _, model in
            model.loadBackups()
            let rows: [JSONObject] = model.backups.map { b in
                ["name": b.name, "kind": b.kind.rawValue, "date": b.date.map(JSON.date) ?? NSNull(), "addons": b.addonIDs.count,
                 "bytes": b.bytes, "zip": b.zip?.path ?? NSNull()]
            }
            return ["folder": model.prefs.backupFolder.path, "game": model.prefs.backupGameID, "backups": rows]
        },
        AgentCommand(name: "backups create", summary: "Back up SavedVariables, settings files, and the addon list now, in Minion's format.",
                     example: "macminion backups create --json") { _, model in
            await model.backUp()
            if let error = model.backupError { throw AgentError.invalid(error) }
            return ["backup": model.backups.first?.name ?? "", "message": model.backupMessage ?? ""]
        },
        AgentCommand(name: "backups restore", summary: "Restore a backup by name (2026-09-14, or Initial). Saves the current state first.",
                     params: [.init(name: "name", required: true, positional: true, help: "a name from `macminion backups list`"),
                              .init(name: "no-files", kind: .boolean, help: "leave SavedVariables and settings files as they are"),
                              .init(name: "no-install", kind: .boolean, help: "don't install addons missing from the backup's list"),
                              .init(name: "remove-others", kind: .boolean, help: "move installed addons not on the list to the Trash")],
                     example: "macminion backups restore 2026-09-14 --yes --json", destructive: true) { args, model in
            model.loadBackups()
            let name = try args.required("name")
            guard let backup = model.backups.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw AgentError.notFound("no backup named \(name). Run `macminion backups list`")
            }
            let options = AppModel.RestoreOptions(files: try args.bool("no-files") != true, reinstallMissing: try args.bool("no-install") != true,
                                                  removeOthers: try args.bool("remove-others") == true)
            guard args.confirmed else {
                return ["restored": false, "backup": backup.name, "wouldRestoreFiles": options.files && backup.zip != nil,
                        "addonsOnList": backup.addonIDs.count, "removeOthers": options.removeOthers,
                        "gameRunning": model.gameIsRunning, "hint": "add --yes to restore; the current state is saved first"]
            }
            if model.gameIsRunning { throw AgentError.invalid("Quit Elder Scrolls Online first: it rewrites SavedVariables when it quits") }
            await model.restore(backup, options: options)
            if let error = model.backupError { throw AgentError.invalid(error) }
            return ["restored": true, "backup": backup.name, "message": model.backupMessage ?? ""]
        },
        AgentCommand(name: "updates install", summary: "Update every addon that has an update, except ignored ones.",
                     example: "macminion updates install --yes --json", destructive: true) { args, model in
            let before = model.updates.map { ($0.id, $0.catalog.name) }
            guard args.confirmed else {
                return ["updated": false, "wouldUpdate": before.map { ["id": $0.0, "name": $0.1] },
                        "total": before.count, "hint": "add --yes to update"]
            }
            await model.updateAll()
            let failed = before.compactMap { id, name in model.errors[id].map { ["id": id, "name": name, "error": $0] } }
            return ["updated": before.count - failed.count, "failed": failed, "remaining": model.updates.count]
        },
        AgentCommand(name: "addons ignore", summary: "Skip an addon in Update All and the update count, or stop skipping it.",
                     params: [.init(name: "id", required: true, positional: true, help: "the ESOUI id of an installed addon"),
                              .init(name: "off", kind: .boolean, help: "stop ignoring it")],
                     example: "macminion addons ignore 1146 --json") { args, model in
            let addon = try installedAddon(args, model)
            model.setIgnored(addon.id, try args.bool("off") != true)
            await model.rescan()
            return json(addon.catalog, model.installed(addon.id))
        },
        AgentCommand(name: "addons enable", summary: "Turn an installed addon on in every character's AddOnSettings.txt block (and #Default).",
                     params: [.init(name: "id", required: true, positional: true, help: "the ESOUI id of an installed addon")],
                     example: "macminion addons enable 1146 --yes --json", destructive: true) { args, model in
            let addon = try installedAddon(args, model)
            guard args.confirmed else {
                return ["enabled": false, "wouldEnable": addon.record.dirs, "addon": json(addon.catalog, addon),
                        "hint": "add --yes to turn the addon on"]
            }
            await model.gameFolder.setAddonLoadEnabled(dirs: addon.record.dirs, enabled: true)
            if let error = model.gameFolder.errorMessage { throw AgentError.invalid(error) }
            return json(addon.catalog, model.installed(addon.id))
        },
        AgentCommand(name: "addons disable", summary: "Turn an installed addon off in every character's AddOnSettings.txt block (and #Default).",
                     params: [.init(name: "id", required: true, positional: true, help: "the ESOUI id of an installed addon")],
                     example: "macminion addons disable 1146 --yes --json", destructive: true) { args, model in
            let addon = try installedAddon(args, model)
            guard args.confirmed else {
                return ["disabled": false, "wouldDisable": addon.record.dirs, "addon": json(addon.catalog, addon),
                        "hint": "add --yes to turn the addon off"]
            }
            await model.gameFolder.setAddonLoadEnabled(dirs: addon.record.dirs, enabled: false)
            if let error = model.gameFolder.errorMessage { throw AgentError.invalid(error) }
            return json(addon.catalog, model.installed(addon.id))
        },
        AgentCommand(name: "addons remove", summary: "Move an installed addon's folders to the Trash. Saved settings stay.",
                     params: [.init(name: "id", required: true, positional: true, help: "the ESOUI id of an installed addon")],
                     example: "macminion addons remove 1146 --yes --json", destructive: true) { args, model in
            let addon = try installedAddon(args, model)
            let shown = json(addon.catalog, addon)
            guard args.confirmed else {
                return ["removed": false, "wouldTrash": addon.record.dirs, "addon": shown, "hint": "add --yes to move the folders to the Trash"]
            }
            await model.remove(addon)
            if let error = model.errors[addon.id] { throw AgentError.invalid(error) }
            return ["removed": true, "trashed": addon.record.dirs, "addon": shown]
        },
        AgentCommand(name: "addons summarize", summary: "Ask the AI provider set in Settings what changed since the installed version.",
                     params: [.init(name: "id", required: true, positional: true, help: "the ESOUI id")],
                     example: "macminion addons summarize 7 --json") { args, model in
            let addon = try catalogAddon(args, model)
            await model.summarize(addon.id)
            if let error = model.summaryErrors[addon.id] { throw AgentError.invalid(error) }
            return ["id": addon.id, "name": addon.name, "summary": model.summaries[addon.id] ?? "", "by": model.aiSource]
        },
        AgentCommand(name: "updates summarize", summary: "Ask the AI provider what every pending update brings, in one digest.",
                     example: "macminion updates summarize --json") { _, model in
            guard !model.updates.isEmpty else { return ["digest": "", "updates": 0] }
            await model.digestUpdates()
            model.showDigest = false
            if let error = model.digestError { throw AgentError.invalid(error) }
            return ["digest": model.digest ?? "", "updates": model.updates.count, "by": model.aiSource]
        },
        AgentCommand(name: "ai models", summary: "List the Ollama server's chat models, best for summaries first, and the recommended one.",
                     example: "macminion ai models --json", readOnly: true) { _, model in
            let base = model.prefs.aiConfig.ollamaURL
            let models = try await AIClient.ollamaModels(at: base)
            let loaded = await AIClient.loadedModels(at: base)
            let host = HostProfile.current()
            let speeds = model.prefs.modelSpeeds
            let ranked = ModelAdvisor.rank(models, host: host, loaded: loaded, speeds: speeds).map(\.name)
            let pick = ModelAdvisor.recommend(models, host: host, loaded: loaded, speeds: speeds)
            let rows: [JSONObject] = models.map { m in
                ["name": m.name, "billions": (m.billions * 10).rounded() / 10, "bytes": m.bytes, "loaded": loaded.contains(m.name),
                 "tools": m.tools.map { $0 as Any } ?? NSNull(),
                 "rank": ranked.firstIndex(of: m.name).map { $0 + 1 as Any } ?? NSNull(),
                 "tokensPerSecond": speeds[m.name].map { ($0.tokensPerSecond * 10).rounded() / 10 as Any } ?? NSNull()]
            }
            let recommended: Any = pick.map { ["model": $0.model, "reason": $0.reason] as JSONObject } ?? NSNull()
            let hostInfo: JSONObject = ["chip": host.chip, "memoryBytes": host.memoryBytes, "availableBytes": host.availableBytes,
                                        "performanceCores": host.performanceCores]
            return ["server": model.prefs.ollamaURL, "current": model.prefs.ollamaModel, "host": hostInfo,
                    "recommended": recommended, "models": rows]
        },
        AgentCommand(name: "ai benchmark", summary: "Measure the three best Ollama candidates' speed on this Mac, then recommend again.",
                     params: [.init(name: "models", help: "comma-separated model names instead of the top three")],
                     example: "macminion ai benchmark --json") { args, model in
            let base = model.prefs.aiConfig.ollamaURL
            let models = try await AIClient.ollamaModels(at: base)
            let host = HostProfile.current()
            let loadedNow = await AIClient.loadedModels(at: base)
            let names = args.string("models")?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                ?? ModelAdvisor.rank(models, host: host, loaded: loadedNow).prefix(3).map(\.name)
            var results: [JSONObject] = []
            for name in names {
                do {
                    let speed = try await AIClient.benchmark(name, at: base)
                    model.prefs.modelSpeeds[name] = speed
                    results.append(["model": name, "tokensPerSecond": (speed.tokensPerSecond * 10).rounded() / 10,
                                    "loadSeconds": (speed.loadSeconds * 10).rounded() / 10])
                } catch {
                    results.append(["model": name, "error": error.localizedDescription])
                }
            }
            let pick = ModelAdvisor.recommend(models, host: HostProfile.current(), loaded: await AIClient.loadedModels(at: base),
                                              speeds: model.prefs.modelSpeeds)
            let recommended: Any = pick.map { ["model": $0.model, "reason": $0.reason] as JSONObject } ?? NSNull()
            return ["results": results, "recommended": recommended]
        },
        AgentCommand(name: "addons recommend", summary: "Ask the AI provider which uninstalled addons would add something to what is installed.",
                     params: [.init(name: "refresh", kind: .boolean, help: "ask again instead of showing the saved suggestions")],
                     example: "macminion addons recommend --refresh --json") { args, model in
            if try args.bool("refresh") == true || model.suggestionsStale {
                await model.suggestAddons()
                if let error = model.suggestError { throw AgentError.invalid(error) }
            }
            var rows: [JSONObject] = model.suggestions.map { s in
                var row = json(s.addon)
                row["reason"] = s.reason
                return row
            }
            if model.needsCompanion {
                rows.insert(["name": CompanionData.displayName, "folder": CompanionData.folderName,
                             "reason": CompanionData.recommendReason, "companion": true], at: 0)
            }
            return ["suggestions": rows, "made": model.suggestionsDate.map(JSON.date) ?? NSNull(), "by": model.aiSource,
                    "companionRecommended": model.needsCompanion]
        },
        AgentCommand(name: "open", summary: "Show a page in the window, optionally with an addon selected.",
                     params: [.init(name: "page", required: true, positional: true,
                                    help: SidebarItem.allCases.map(\.rawValue).joined(separator: ", ")),
                              .init(name: "addon", kind: .integer, help: "the ESOUI id to select")],
                     example: "macminion open findMore --addon 7") { args, model in
            let name = try args.required("page")
            guard let page = SidebarItem(rawValue: name) else {
                throw AgentError.usage("no page \"\(name)\". Pages: \(SidebarItem.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            let id = try args.string("addon").map { _ in try args.int("addon", default: 0) }
            model.open(page, selecting: id)
            return ["page": page.rawValue, "addon": id.map { $0 as Any } ?? NSNull()] as JSONObject
        },
    ] + savedVariables + characters

    static func ratingFilter(_ raw: String) throws -> RatingFilter {
        switch raw {
        case "up": .liked
        case "down": .disliked
        case "unrated": .unrated
        case "not-down": .hideDisliked
        default: throw AgentError.usage("--rating must be up, down, unrated, or not-down, not \"\(raw)\"")
        }
    }

    static let statusNames: [String: AddonStatus] = ["update": .updateAvailable, "uptodate": .upToDate,
                                                     "ignored": .ignored, "unknown": .versionUnknown]

    static func json(_ addon: CatalogAddon, _ installed: InstalledAddon? = nil) -> JSONObject {
        var out: JSONObject = ["rating": AgentRouter.model?.rating(addon.id)?.rawValue ?? "none", "id": addon.id, "name": addon.name, "author": addon.author, "latest": addon.version,
                               "updated": JSON.date(addon.date), "downloads": addon.downloads, "category": addon.categoryID,
                               "url": addon.infoURL?.absoluteString ?? NSNull()]
        if let installed {
            out["installed"] = installed.installedVersion ?? NSNull()
            out["status"] = statusNames.first { $0.value == installed.status }?.key ?? ""
            out["folders"] = installed.record.dirs
            let load = AgentRouter.model?.addonLoadState(dirs: installed.record.dirs) ?? .disabled
            out["load"] = load.rawValue
        } else {
            out["status"] = "not installed"
        }
        return out
    }

    static func json(_ installed: InstalledAddon) -> JSONObject { json(installed.catalog, installed) }

    static func page(_ items: [JSONObject], _ args: Args, key: String, defaultLimit: Int) throws -> JSONObject {
        let limit = try args.int("limit", default: defaultLimit)
        let offset = try args.int("offset", default: 0)
        let slice = Array(items.dropFirst(offset).prefix(limit))
        var out: JSONObject = [key: slice, "total": items.count]
        if offset + slice.count < items.count { out["nextOffset"] = offset + slice.count }
        return out
    }

    static func catalogAddon(_ args: Args, _ model: AppModel) throws -> CatalogAddon {
        let raw = try args.required("id")
        guard let id = Int(raw) else { throw AgentError.usage("--id must be an ESOUI id (a number), not \"\(raw)\"") }
        guard let addon = model.catalogAddon(id) else {
            throw AgentError.notFound("no ESOUI addon with id \(id). Run `macminion catalog search <name>`")
        }
        return addon
    }

    static func installedAddon(_ args: Args, _ model: AppModel) throws -> InstalledAddon {
        let addon = try catalogAddon(args, model)
        guard let installed = model.installed(addon.id) else {
            throw AgentError.notFound("\(addon.name) (\(addon.id)) is not installed. Run `macminion addons list`")
        }
        return installed
    }
}
