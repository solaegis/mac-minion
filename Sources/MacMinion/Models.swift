import AppKit
import Foundation
import MacMinionKit

/// The sidebar pages. Snapshot mode walks through every case.
enum SidebarItem: String, CaseIterable, Identifiable {
    case overview, installed, updates, findMore, backups, gameFolder

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: String(localized: "Overview")
        case .installed: String(localized: "Installed")
        case .updates: String(localized: "Updates")
        case .findMore: String(localized: "Find More")
        case .backups: String(localized: "Backups")
        case .gameFolder: String(localized: "Game Folder")
        }
    }

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .installed: "puzzlepiece.extension"
        case .updates: "arrow.down.circle"
        case .findMore: "magnifyingglass"
        case .backups: "clock.arrow.circlepath"
        case .gameFolder: "folder.badge.gearshape"
        }
    }

    /// Still evolving; show a flask after the title in the sidebar.
    var isExperimental: Bool {
        self == .gameFolder
    }
}

/// What the detail column shows.
enum Selection: Hashable {
    case addon(Int)
    case folder(String)
}

enum CatalogSort: String, CaseIterable, Identifiable {
    case downloads, monthly, favorites, newest, name

    var id: String { rawValue }

    var title: String {
        switch self {
        case .downloads: String(localized: "Most Downloaded")
        case .monthly: String(localized: "Popular This Month")
        case .favorites: String(localized: "Most Favorited")
        case .newest: String(localized: "Recently Updated")
        case .name: String(localized: "Name")
        }
    }
}

/// How Installed is ordered inside each section.
enum InstalledSort: String, CaseIterable, Identifiable {
    case name, author, newest, downloads

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: String(localized: "Name")
        case .author: String(localized: "Author")
        case .newest: String(localized: "Recently Updated on ESOUI")
        case .downloads: String(localized: "Most Downloaded")
        }
    }
}

/// Full-size ESOUI preview image shown in a sheet from the detail thumbnail or Addons menu.
struct AddonImagePreview: Identifiable, Equatable {
    let url: URL
    let name: String
    var id: String { url.absoluteString }
}

/// App-wide state that menus, toolbars, and views share.
@Observable
final class AppModel {
    /// The page and selection come back at the next launch (`WindowState`).
    var sidebar: SidebarItem? = WindowState.saved.page {
        didSet { WindowState.save(page: sidebar, to: WindowState.store) }
    }
    var selection: Selection? = WindowState.saved.selection {
        didSet { WindowState.save(selection: selection, to: WindowState.store) }
    }
    /// Selected after the next page change (the Overview opens an addon on another page).
    var pendingSelection: Selection?
    /// The Customize Overview sheet is open.
    var customizingOverview = false
    /// Providers you allowed to see saved values this session (S-076), and the question waiting for you.
    var valuesApproved: Set<AIProvider> = []
    var valuesRequest: ValuesRequest?
    /// Settings reopens on the last tab. Test and snapshot runs leave it alone.
    var settingsTab: SettingsTab = SettingsTab(rawValue: UserDefaults.standard.string(forKey: "settings.tab") ?? "") ?? .general {
        didSet { if !Store.isOverridden { UserDefaults.standard.set(settingsTab.rawValue, forKey: "settings.tab") } }
    }

    // Catalog
    private(set) var catalog: [CatalogAddon] = []
    private(set) var categories: [AddonCategory] = []
    private(set) var catalogDate: Date?
    private(set) var isRefreshing = false
    /// Goes up when Check for Updates or Update All finishes, so Overview remounts with fresh numbers.
    private(set) var overviewReloadID = 0
    var refreshError: String?
    var search = ""
    var sort: CatalogSort = .downloads
    /// Find More's filters. `category` is part of them.
    var findMoreFilter = BrowseFilter()
    var category: Int? {
        get { findMoreFilter.category }
        set { findMoreFilter.category = newValue }
    }

    // Installed filters
    var installedFilter = BrowseFilter()
    var installedSearch = ""
    var installedSort: InstalledSort = .name

    // Installed
    private(set) var installed: [InstalledAddon] = []
    private(set) var unmatched: [UnmatchedFolder] = []
    private(set) var state = SavedState()
    private(set) var details: [Int: AddonDetails] = [:]
    /// Bytes on disk in the AddOns folder, after a scan.
    private(set) var addonsSize: Int64?
    /// Every library installed addons ask for (DependsOn, OptionalDependsOn) that isn't in AddOns.
    private(set) var allMissingLibraries: [MissingLibrary] = []

    /// The ones to show: an optional library with a thumbs down stays hidden; a required one always shows,
    /// since the addon that needs it won't load without it.
    var missingLibraries: [MissingLibrary] {
        allMissingLibraries.filter { $0.required || rating($0.addon.id) != .down }
    }
    private(set) var installingLibraries = false
    /// True once AddOns was read and matched since launch.
    private(set) var hasScanned = false
    /// ESO Mac Minion is in AddOns. It is not on ESOUI, so it is kept out of unmatched.
    private(set) var companionInstalled = false
    private(set) var companionManifest: Manifest?
    /// Last snapshot from SavedVariables, when the companion has written one.
    var companionSnapshot: CompanionSnapshot?
    private(set) var companionBusy = false
    var companionError: String?
    /// The AddOns folder has been read and the companion is not there.
    var needsCompanion: Bool { hasScanned && !companionInstalled }
    /// Show the companion on Installed while no status/category filter is on, and the search matches.
    var showCompanion: Bool {
        guard companionInstalled, !installedFilter.isActive else { return false }
        let query = installedSearch.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return CompanionData.displayName.localizedStandardContains(query)
            || CompanionData.folderName.localizedStandardContains(query)
            || (companionManifest?.author?.localizedStandardContains(query) ?? false)
    }
    /// Installed catalog addons, unmatched folders, and the companion when it is present.
    var addonCount: Int { installed.count + unmatched.count + (companionInstalled ? 1 : 0) }
    /// Launch finished loading: the first scan ran, or there was no catalog to scan against.
    private(set) var startupDone = false
    var isReady: Bool { hasScanned || startupDone }
    private(set) var scanError: String?

    // Work in progress
    private(set) var busy: Set<Int> = []
    var errors: [Int: String] = [:]
    private(set) var batch: (done: Int, total: Int)?
    var pendingRemoval: InstalledAddon?
    /// An undo or redo that couldn't run, shown as an alert.
    var undoFailure: UndoFailure?
    /// A folder not on ESOUI, waiting for the user to confirm its removal.
    var pendingFolderRemoval: UnmatchedFolder?

    // Settings
    var addonsFolder: URL {
        didSet {
            if !Store.isOverridden { UserDefaults.standard.set(addonsFolder.path, forKey: "addons.path") }
            Task { await rescan() }
        }
    }
    /// App Store builds need a user-picked AddOns folder (security-scoped bookmark) before scanning.
    var needsAddonsFolderAccess: Bool {
        SecurityScopedFolders.required && !SecurityScopedFolders.hasBookmark(SecurityScopedFolders.addonsKey)
            && !Store.isOverridden
    }
    let prefs = Preferences()

    // AI
    private(set) var summaries: [Int: String] = [:]
    private(set) var summarizing: Set<Int> = []
    var summaryErrors: [Int: String] = [:]
    private(set) var digest: String?
    private(set) var isDigesting = false
    var digestError: String?
    var showDigest = false
    /// Full-size ESOUI preview image sheet for the selected addon.
    var addonImagePreview: AddonImagePreview?
    private(set) var isSuggesting = false
    /// One-line descriptions by ESOUI id, for suggestions. Saved, since descriptions rarely change.
    private(set) var blurbs: [Int: String] = Store.loadBlurbs()
    var suggestError: String?
    /// Update ids already announced, so a notification only fires for new ones.
    private var notified: Set<Int> = []

    /// Seed and test runs use canned data and never touch the network.
    let offline: Bool
    private let client = MMOUIClient()
    private var started = false

    init(offline: Bool = Store.isOverridden) {
        self.offline = offline
        if Store.isOverridden {
            // A game folder of its own, so the store's files don't show on the Game Folder page.
            addonsFolder = Store.directory.appending(path: "live/AddOns", directoryHint: .isDirectory)
        } else if let bookmarked = SecurityScopedFolders.access(key: SecurityScopedFolders.addonsKey) {
            addonsFolder = bookmarked
        } else if let path = UserDefaults.standard.string(forKey: "addons.path") {
            addonsFolder = URL(fileURLWithPath: path, isDirectory: true)
            // Direct builds: path is enough. App Store: wait for Choose… to grant a bookmark.
        } else {
            addonsFolder = AddonsLocation.live
        }
        if !Store.isOverridden {
            _ = SecurityScopedFolders.access(key: SecurityScopedFolders.backupKey)
        }
        state = Store.loadState()
        watchGame()
        UndoStash.clear()
        MainUndo.onFailure = { [weak self] title, why in self?.undoFailure = UndoFailure(title: title, message: why) }
    }

    /// Sets the AddOns folder from a user-picked URL and stores a security-scoped bookmark when required.
    func setAddonsFolderFromPicker(_ url: URL) {
        SecurityScopedFolders.remember(url, key: SecurityScopedFolders.addonsKey)
        addonsFolder = url
    }

    // MARK: Derived lists

    /// The newest game version the catalog mentions, for "works with the current game version".
    var currentGame: GameVersion? { CurrentGame.current(in: catalog) }

    /// Installed, after the search box, filters, and sort.
    var filteredInstalled: [InstalledAddon] {
        let query = installedSearch.trimmingCharacters(in: .whitespaces)
        let cats = installedFilter.category.map { AddonCategory.descendants(of: $0, in: categories) }
        let game = installedFilter.compatibleOnly ? currentGame?.version : nil
        var list = installed.filter { a in
            (query.isEmpty || a.catalog.name.localizedStandardContains(query) || a.catalog.author.localizedStandardContains(query)
                || a.record.dirs.contains { $0.localizedStandardContains(query) })
                && installedFilter.matches(a.catalog, installed: a, rating: rating(a.id), categories: cats, currentGame: game)
        }
        switch installedSort {
        case .name: list.sort { $0.catalog.name.localizedStandardCompare($1.catalog.name) == .orderedAscending }
        case .author: list.sort { $0.catalog.author.localizedStandardCompare($1.catalog.author) == .orderedAscending }
        case .newest: list.sort { $0.catalog.date > $1.catalog.date }
        case .downloads: list.sort { $0.catalog.downloads > $1.catalog.downloads }
        }
        return list
    }

    /// Folders not on ESOUI have no category, status, or rating: they show only while no filter is on.
    var filteredUnmatched: [UnmatchedFolder] {
        guard !installedFilter.isActive else { return [] }
        let query = installedSearch.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? unmatched : unmatched.filter { $0.title.localizedStandardContains(query) || $0.folder.localizedStandardContains(query) }
    }

    var installedFiltered: Bool { installedFilter.isActive || !installedSearch.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Categories with at least one installed addon, and how many.
    var installedCategories: [(category: AddonCategory, count: Int)] {
        let counts = Dictionary(grouping: installed, by: \.catalog.categoryID).mapValues(\.count)
        return categories.compactMap { c in counts[c.id].map { (c, $0) } }.sorted { $0.category.title < $1.category.title }
    }

    func clearInstalledFilters() {
        installedFilter = BrowseFilter()
        installedSearch = ""
    }

    func clearFindMoreFilters() {
        findMoreFilter = BrowseFilter()
        search = ""
    }

    var updates: [InstalledAddon] { installed.filter { $0.status == .updateAvailable } }

    var history: [HistoryEvent] { state.history }

    func installed(_ id: Int) -> InstalledAddon? { installed.first { $0.id == id } }

    func catalogAddon(_ id: Int) -> CatalogAddon? { catalog.first { $0.id == id } }

    /// Find More: catalog addons that aren't installed, filtered and sorted as the toolbar says. Filtered to one
    /// creator, it shows all their work, installed ones too (S-065).
    var findMoreResults: [CatalogAddon] { catalogResults(includeInstalled: findMoreFilter.author != nil) }

    func catalogResults(includeInstalled: Bool) -> [CatalogAddon] {
        let have = Set(installed.map(\.id))
        var list = includeInstalled ? catalog : catalog.filter { !have.contains($0.id) }
        if let category {
            let ids = AddonCategory.descendants(of: category, in: categories)
            list = list.filter { ids.contains($0.categoryID) }
        }
        let query = search.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            list = list.filter {
                $0.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                    || $0.author.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
        var rest = findMoreFilter
        rest.category = nil
        if rest.isActive {
            let game = currentGame?.version
            list = list.filter { rest.matches($0, installed: nil, rating: rating($0.id), categories: nil, currentGame: game) }
        }
        switch sort {
        case .downloads: list.sort { $0.downloads > $1.downloads }
        case .monthly: list.sort { $0.downloadsMonthly > $1.downloadsMonthly }
        case .favorites: list.sort { $0.favorites > $1.favorites }
        case .newest: list.sort { $0.date > $1.date }
        case .name: list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        return list
    }

    var statusLine: String {
        if let batch { return String(localized: "Updating \(min(batch.done + 1, batch.total)) of \(batch.total)…") }
        if isRefreshing { return String(localized: "Checking ESOUI…") }
        if scanError != nil { return String(localized: "Can't read the AddOns folder") }
        if refreshError != nil { return String(localized: "Couldn't refresh the catalog") }
        guard let catalogDate else { return String(localized: "Catalog not loaded") }
        return String(localized: "\(catalog.count) addons") + " · "
            + String(localized: "updated \(catalogDate.formatted(.relative(presentation: .named)))")
    }

    /// Window subtitle on Game Folder: SavedVariables count, total size, and when they were last read.
    var gameFolderStatusLine: String {
        if gameFolder.inspectorBusy { return String(localized: "Reading SavedVariables…") }
        let count = gameFolder.savedVariables.count
        let total = gameFolder.savedVariables.reduce(Int64(0)) { $0 + $1.bytes }
        let size = total.formatted(.byteCount(style: .file))
        let files = String(localized: "\(count) SavedVariables files") + " · " + size
        if let at = gameFolder.readAt {
            return files + " · " + String(localized: "read \(at.formatted(.relative(presentation: .named)))")
        }
        return files
    }

    // MARK: Start and refresh

    func start() async {
        guard !started else { return }
        started = true
        if !Store.isOverridden { importFromMinionIfNeeded() }
        if let cached = await Store.loadCatalog() {
            catalog = cached.addons
            categories = cached.categories
            catalogDate = cached.date
        }
        await rescan()
        // With a cached catalog the first scan is done; without one, only after the download.
        if offline || hasScanned { startupDone = true }
        guard !offline else { return }
        await refresh()
        startupDone = true
        loadBackups()
        await backUpIfDue()
        Task { await checkLoop() }
    }

    /// Downloads the catalog again, rescans AddOns, and installs updates when that is turned on.
    func refresh() async {
        guard !offline, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            async let addonData = client.catalogData()
            async let categoryData = client.categoriesData()
            let (a, c) = try await (addonData, categoryData)
            let decoded = try await Task.detached { (try MMOUIClient.decodeCatalog(a), try MMOUIClient.decodeCategories(c)) }.value
            catalog = decoded.0
            categories = decoded.1
            catalogDate = .now
            refreshError = nil
            details = [:]
            Store.saveCatalog(addons: a, categories: c)
        } catch {
            refreshError = error.localizedDescription
        }
        await rescan()
        let fresh = updates.filter { !notified.contains($0.id) }
        if prefs.notifyUpdates, !fresh.isEmpty, !prefs.autoUpdate {
            Notifier.updatesReady(fresh.map { Usage.shortName($0.catalog.name) })
        }
        notified = Set(updates.map(\.id))
        if prefs.autoUpdate, !updates.isEmpty { await updateAll() }
        overviewReloadID += 1
    }

    /// Checks ESOUI on the interval chosen in Settings.
    private func checkLoop() async {
        var last = Date.now
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(60))
            let due = last.addingTimeInterval(Double(prefs.checkInterval.rawValue) * 60)
            if prefs.checkAutomatically, Date.now >= due {
                // Keeps App Nap from stalling downloads while MacMinion runs with no window.
                let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                                     reason: String(localized: "Checking ESOUI for addon updates"))
                await refresh()
                ProcessInfo.processInfo.endActivity(activity)
                last = .now
            }
            await backUpIfDue()
        }
    }

    /// The rescan running or last run. Each new one waits for it, so scans never overlap.
    private var rescanTask: Task<Void, Never>?

    /// Reads the AddOns folder again and matches it to the catalog.
    func rescan() async {
        let previous = rescanTask
        let task = Task {
            await previous?.value
            await scanAddOns()
        }
        rescanTask = task
        await task.value
    }

    private func scanAddOns() async {
        guard !catalog.isEmpty else { return }
        let folder = addonsFolder
        // Installs and removals can finish while the folder is read; their records are newer than the scan.
        let recordsBefore = state.records
        let (scanned, nested, size) = await Task.detached {
            (AddonMatcher.scan(folder), AddonMatcher.nested(folder), Usage.size(of: folder))
        }.value
        guard let folders = scanned else {
            // Keep every record: a folder we can't read says nothing about what is installed.
            scanError = String(localized: "Can't read the AddOns folder. Check that it exists and that MacMinion may open Documents.")
            return
        }
        scanError = nil
        addonsSize = size
        let result = AddonMatcher.match(folders: folders, catalog: catalog, records: state.records)
        installed = result.installed
        unmatched = result.unmatched
        if let found = folders.first(where: { CompanionData.isCompanionFolder($0.key) }) {
            companionInstalled = true
            companionManifest = found.value ?? nil
        } else {
            companionInstalled = false
            companionManifest = nil
        }
        allMissingLibraries = LibraryAdvisor.missing(folders: folders, nested: nested, catalog: catalog)
        // An empty folder with records on file is more likely a wrong folder than a mass uninstall: keep them.
        if !folders.isEmpty || state.records.isEmpty {
            state.records = AddonMatcher.records(scanned: result.records, before: recordsBefore, now: state.records)
        }
        hasScanned = true
        let sv = folder.deletingLastPathComponent().appending(path: "SavedVariables")
        companionSnapshot = await Task.detached { CompanionData.read(in: sv) }.value
        save()
    }

    /// Waits for the first scan after launch, so agents and suggestions never see an empty list by accident.
    func waitUntilReady(seconds: Double = 30) async {
        let deadline = Date.now.addingTimeInterval(seconds)
        while !isReady, Date.now < deadline { try? await Task.sleep(for: .milliseconds(200)) }
    }

    // MARK: Install, update, remove

    func loadDetails(_ id: Int) async throws -> AddonDetails {
        if let cached = details[id] { return cached }
        let fetched = try await client.details(for: id)
        details[id] = fetched
        return fetched
    }

    /// Installs or updates one addon. Errors are kept per addon.
    /// Installs the latest release, or `version` from the ESOUI archive. An older version is pinned:
    /// its updates are ignored until the player installs the latest again.
    /// Registers Undo, which puts back the folders it replaced, unless `registeringUndo` is false; then the
    /// caller registers the returned change with others as one.
    @discardableResult
    func install(_ id: Int, version: ArchivedVersion? = nil, registeringUndo: Bool = true) async -> Reversible? {
        guard !busy.contains(id) else { return nil }
        busy.insert(id)
        errors[id] = nil
        defer { busy.remove(id) }
        do {
            let latest = try await loadDetails(id)
            let older = version.flatMap { VersionText.same($0.version, latest.version) ? nil : $0 }
            let info = older.map { v in
                AddonDetails(id: id, version: v.version, md5: "", fileName: "\(id)-\(v.aid).zip",
                             downloadURL: archiveURL(id: id, aid: v.aid))
            } ?? latest
            let previous = state.records[id] ?? installed(id)?.record
            let previousVersion = previous?.version ?? installed(id)?.installedVersion
            let stash = UndoStash.make()
            var record = try await Installer(addons: addonsFolder).install(info, stash: stash.old)
            // Older archive installs are pinned. Installing the latest (Update, Reinstall, or the
            // newest Version menu entry) clears the pin, including a prior Ignore Updates.
            record.ignored = older != nil
            let saved = state.records[id]
            state.records[id] = record
            let event = HistoryEvent(date: .now, addonID: id, name: catalogAddon(id)?.name ?? "Addon \(id)", version: info.version,
                                     previousVersion: previousVersion, kind: previous == nil ? .install : .update)
            state.record([event])
            save()
            await rescan()
            let change = installChange(id: id, before: saved, after: record, oldDirs: FolderExchange.folders(in: stash.old),
                                       stash: stash, event: event,
                                       name: previous == nil ? String(localized: "Install Addon") : String(localized: "Update Addon"))
            if registeringUndo { MainUndo.register(change) }
            return change
        } catch {
            errors[id] = error.localizedDescription
            return nil
        }
    }

    /// Undo swaps the installed folders for the ones the install replaced (none for a first install), and
    /// puts back the record and history; Redo swaps them again. No download either way.
    private func installChange(id: Int, before: InstallRecord?, after: InstallRecord, oldDirs: [String],
                               stash: (old: URL, new: URL), event: HistoryEvent, name: String) -> Reversible {
        let addons = addonsFolder
        return Reversible(name: name, undo: { [weak self] in
            try FolderExchange.exchange(in: addons, takeOut: after.dirs, to: stash.new, putIn: oldDirs, from: stash.old)
            guard let self else { return }
            state.records[id] = before
            state.history.removeAll { $0.id == event.id }
            await afterAddonUndo(id)
        }, redo: { [weak self] in
            try FolderExchange.exchange(in: addons, takeOut: oldDirs, to: stash.old, putIn: after.dirs, from: stash.new)
            guard let self else { return }
            state.records[id] = after
            state.record([event])
            await afterAddonUndo(id)
        })
    }

    /// Saves, reads AddOns again, and shows the addon an undo or redo changed.
    private func afterAddonUndo(_ id: Int) async {
        save()
        await rescan()
        if installed(id) != nil, sidebar != .findMore { open(.installed, selecting: id) }
    }

    /// Updates every addon with an update, as many at a time as Settings allows.
    func updateAll() async {
        let ids = updates.map(\.id)
        guard batch == nil, !ids.isEmpty else { return }
        batch = (0, ids.count)
        defer { batch = nil }
        var changes: [Reversible] = []
        await withTaskGroup(of: Reversible?.self) { group in
            var next = 0
            for _ in 0..<min(prefs.concurrentUpdates, ids.count) {
                let id = ids[next]
                next += 1
                group.addTask { await self.install(id, registeringUndo: false) }
            }
            while let change = await group.next() {
                batch?.done += 1
                if let change { changes.append(change) }
                if next < ids.count {
                    let id = ids[next]
                    next += 1
                    group.addTask { await self.install(id, registeringUndo: false) }
                }
            }
        }
        // One Edit › Undo for the whole run.
        if let all = Reversible.group(String(localized: "Update All"), changes) { MainUndo.register(all) }
        overviewReloadID += 1
    }

    /// Installs the given missing libraries, or all of them, one after another.
    func installLibraries(_ libraries: [MissingLibrary]? = nil) async {
        guard !installingLibraries else { return }
        installingLibraries = true
        defer { installingLibraries = false }
        var changes: [Reversible] = []
        for library in libraries ?? missingLibraries {
            if let change = await install(library.addon.id, registeringUndo: false) { changes.append(change) }
        }
        if let all = Reversible.group(String(localized: "Install Libraries"), changes) { MainUndo.register(all) }
    }

    func setIgnored(_ id: Int, _ ignored: Bool) {
        guard let was = state.records[id]?.ignored, was != ignored else { return }
        state.records[id]?.ignored = ignored
        registerUndo(ignored ? String(localized: "Ignore Updates") : String(localized: "Stop Ignoring Updates")) { $0.setIgnored(id, was) }
        save()
        Task { await rescan() }
    }

    /// Aggregate load state from AddOnSettings.txt for these installed folders.
    func addonLoadState(dirs: [String]) -> AddOnChoices.LoadState {
        gameFolder.addonLoadState(dirs: dirs)
    }

    /// Cycles Enabled → Disabled, or Mixed/Disabled → Enabled, for every character block.
    func cycleAddonLoad(dirs: [String]) async {
        let enable = addonLoadState(dirs: dirs) != .enabled
        await gameFolder.setAddonLoadEnabled(dirs: dirs, enabled: enable)
        if let error = gameFolder.errorMessage {
            scanError = error
        }
    }

    /// Moves the addon's folders to the Trash.
    /// Moves a folder that isn't on ESOUI to the Trash.
    func removeFolder(_ folder: UnmatchedFolder) async {
        do {
            let trashed = try Installer(addons: addonsFolder).remove([folder.folder])
            if selection == .folder(folder.folder) { selection = nil }
            await rescan()
            MainUndo.register(.trash(String(localized: "Move Folder to Trash"), items: trashed) { [weak self] undone in
                guard let self else { return }
                await rescan()
                if undone { open(.installed); selection = .folder(folder.folder) }
            })
        } catch {
            scanError = String(localized: "Couldn't move \(folder.folder) to the Trash: \(error.localizedDescription)")
        }
    }

    /// The folder to copy into AddOns: a seeded copy in test runs, otherwise the one bundled with the app.
    func companionSourceURL() -> URL? {
        let seeded = Store.directory.appending(path: "companion-src/\(CompanionData.folderName)")
        if FileManager.default.fileExists(atPath: seeded.appending(path: "\(CompanionData.folderName).txt").path) { return seeded }
        if let bundled = Bundle.main.resourceURL?.appending(path: CompanionData.folderName),
           FileManager.default.fileExists(atPath: bundled.appending(path: "\(CompanionData.folderName).txt").path) {
            return bundled
        }
        return nil
    }

    /// Copies the bundled companion into AddOns. The game must be closed.
    func installCompanion() async {
        guard !companionBusy else { return }
        companionBusy = true
        companionError = nil
        defer { companionBusy = false }
        guard !gameIsRunning else {
            companionError = String(localized: "Quit Elder Scrolls Online first: it rewrites AddOns when it quits.")
            return
        }
        guard let source = companionSourceURL() else {
            companionError = InstallError.companionMissing.localizedDescription
            return
        }
        do {
            try CompanionInstaller.install(from: source, into: addonsFolder)
            await rescan()
            await gameFolder.scan()
        } catch {
            companionError = error.localizedDescription
        }
    }

    /// What the companion last recorded for this installed addon, by its folder name.
    func companionState(for addon: InstalledAddon) -> CompanionAddonState? {
        addon.record.dirs.lazy.compactMap { self.companionSnapshot?.addons[$0] }.first
    }

    /// Lua errors last session for this addon's folders.
    func companionErrorCount(for addon: InstalledAddon) -> Int {
        companionSnapshot?.errors.filter { error in
            addon.record.dirs.contains { $0.caseInsensitiveCompare(error.addon ?? "") == .orderedSame }
        }.reduce(0) { $0 + $1.count } ?? 0
    }

    /// Registers Undo, which takes the folders back out of the Trash, unless `registeringUndo` is false; then
    /// the caller registers the returned change with others as one.
    @discardableResult
    func remove(_ addon: InstalledAddon, registeringUndo: Bool = true) async -> Reversible? {
        do {
            let trashed = try Installer(addons: addonsFolder).remove(addon.record.dirs)
            let id = addon.id, saved = state.records[id]
            state.records[id] = nil
            let event = HistoryEvent(date: .now, addonID: id, name: addon.catalog.name, version: addon.installedVersion, kind: .remove)
            state.record([event])
            if selection == .addon(id), sidebar != .findMore { selection = nil }
            save()
            await rescan()
            let change = Reversible.trash(String(localized: "Remove Addon"), items: trashed) { [weak self] undone in
                guard let self else { return }
                if undone {
                    state.records[id] = saved
                    state.history.removeAll { $0.id == event.id }
                } else {
                    state.records[id] = nil
                    state.record([event])
                    if selection == .addon(id), sidebar != .findMore { selection = nil }
                }
                await afterAddonUndo(id)
            }
            if registeringUndo { MainUndo.register(change) }
            return change
        } catch {
            errors[addon.id] = error.localizedDescription
            return nil
        }
    }

    /// Grid or list for the page on screen (Installed or Find More).
    func setLayout(_ layout: BrowseLayout) {
        switch sidebar {
        case .installed: prefs.installedLayout = layout
        case .findMore: prefs.findMoreLayout = layout
        default: break
        }
    }

    /// Opens a page with one addon selected.
    func open(_ page: SidebarItem, selecting id: Int? = nil) {
        pendingSelection = id.map { .addon($0) }
        if sidebar == page {
            selection = pendingSelection
            pendingSelection = nil
        } else {
            sidebar = page
        }
    }

    func showInFinder(_ dir: String? = nil) {
        let url = dir.map { addonsFolder.appending(path: $0) } ?? addonsFolder
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: AI

    /// What changed between the installed version and the latest, from the changelog.
    func summarize(_ id: Int) async {
        guard !summarizing.contains(id), let addon = catalogAddon(id) else { return }
        summarizing.insert(id)
        summaryErrors[id] = nil
        defer { summarizing.remove(id) }
        do {
            let info = try await loadDetails(id)
            let part = ChangelogText.since(installed(id)?.installedVersion, in: BBCode.plainText(info.changelog),
                                           limit: changelogLimit)
            let prompt = AIPrompts.changes(name: addon.name, installed: installed(id)?.installedVersion,
                                           latest: addon.version, changelog: part.text, shortened: part.shortened)
            summaries[id] = nil
            // The text appears as the model writes it.
            summaries[id] = try await AIClient(config: prefs.aiConfig).stream(system: AIPrompts.system, prompt: prompt) { text in
                await MainActor.run { self.summaries[id] = text }
            }
        } catch {
            summaries[id] = nil
            if let message = AIError.userMessage(error) { summaryErrors[id] = message }
        }
    }

    /// Changelog characters sent per addon. Local models get less, so the prompt fits their context window.
    private var changelogLimit: Int {
        switch prefs.aiProvider {
        case .ollama, .apple: 12_000
        case .off, .claude, .openai: 60_000
        }
    }

    /// Who writes the summaries, for the card and the CLI.
    var aiSource: String {
        switch prefs.aiProvider {
        case .claude: AnthropicProvider.title(for: prefs.claudeModel)
        case .openai: String(localized: "\(OpenAIProvider.title(for: prefs.openAIModel)) on OpenAI")
        case .ollama: String(localized: "\(prefs.ollamaModel) on Ollama")
        case .apple: AppleIntelligence.displayName
        case .off: String(localized: "the assistant")
        }
    }

    /// One digest of every pending update.
    func digestUpdates() async {
        guard !isDigesting, !updates.isEmpty else { return }
        showDigest = true
        isDigesting = true
        digestError = nil
        digest = nil
        defer { isDigesting = false }
        do {
            var items: [(name: String, installed: String?, latest: String, changelog: String)] = []
            let share = max(1_500, changelogLimit / max(updates.count, 1))
            for addon in updates {
                let info = try await loadDetails(addon.id)
                let part = ChangelogText.since(addon.installedVersion, in: BBCode.plainText(info.changelog), limit: share)
                items.append((addon.catalog.name, addon.installedVersion, addon.catalog.version, part.text))
            }
            digest = try await AIClient(config: prefs.aiConfig).stream(system: AIPrompts.system, prompt: AIPrompts.digest(items)) { text in
                await MainActor.run { self.digest = text }
            }
        } catch {
            if let message = AIError.userMessage(error) { digestError = message }
        }
    }

    /// Sends a tiny request to check the AI settings. Returns the answer or throws.
    func testAI() async throws -> String {
        try await AIClient(config: prefs.aiConfig).complete(system: "Answer in five words or fewer.",
                                                           prompt: "Say hello to an Elder Scrolls Online player.")
    }

    // MARK: Backups

    /// Backups in Minion's folder, newest first, then Minion's initial backup.
    private(set) var backups: [Backup] = []
    private(set) var backupBusy: String?
    var backupError: String?
    var backupMessage: String?
    var pendingRestore: Backup?
    /// The backup selected in Backups, for the Addons menu's Restore and Move to Trash.
    var selectedBackupID: Backup.ID?
    var selectedBackup: Backup? { backups.first { $0.id == selectedBackupID } }
    /// A backup waiting for the person to confirm Move to Trash.
    var pendingBackupDeletion: Backup?
    /// View > Hide Inspector: the details column stays closed even with an addon selected.
    var inspectorHidden = false
    /// The SavedVariables file Backups is helping put back (from a damaged-file finding, S-052).
    var backupFocus: String?
    /// Backups that hold `backupFocus`; nil while they're being looked through.
    var backupsHoldingFocus: Set<Backup.ID>?

    /// The folder AddOns sits in (`.../live`): SavedVariables and the settings files are here.
    var gameFolderURL: URL { addonsFolder.deletingLastPathComponent() }

    // MARK: Game folder (GameFolder/GameFolderModel.swift)

    /// Everything the Game Folder pages show and do.
    @ObservationIgnored private(set) lazy var gameFolder = GameFolderModel(app: self)

    /// The self-test sets this, in place of whether ESO is really running, to check that changes wait
    /// for the game to quit. Nil: ask the system.
    var simulatesRunningGame: Bool?

    func loadBackups() {
        backups = MinionBackup.list(backupDir: prefs.backupFolder, gameID: prefs.backupGameID)
    }

    /// Writes today's backup, Minion style, then trims old ones to the number Settings keeps.
    func backUp() async {
        guard backupBusy == nil else { return }
        backupBusy = String(localized: "Backing up…")
        backupError = nil
        defer { backupBusy = nil }
        let game = gameFolderURL, ids = installed.map(\.id), dir = prefs.backupFolder, gameID = prefs.backupGameID
        do {
            let made = try await Task.detached { try MinionBackup.create(gameFolder: game, addonIDs: ids, backupDir: dir, gameID: gameID) }.value
            backupMessage = String(localized: "Backed up \(ids.count) addons and their settings (\(made.bytes.formatted(.byteCount(style: .file)))).")
            pruneBackups()
        } catch {
            backupError = String(localized: "The backup failed: \(error.localizedDescription)")
        }
        loadBackups()
    }

    /// Moves snapshots beyond the number to keep to the Trash. The initial backup is never touched.
    func pruneBackups() {
        let keep = prefs.backupsToKeep
        guard keep > 0 else { return }
        let snapshots = MinionBackup.list(backupDir: prefs.backupFolder, gameID: prefs.backupGameID).filter { $0.kind == .snapshot }
        for old in snapshots.dropFirst(keep) { trash(old) }
    }

    func deleteBackup(_ backup: Backup) {
        let trashed = [backup.zip, backup.addonList].compactMap { $0 }.compactMap { try? TrashMove.trash($0) }
        loadBackups()
        guard !trashed.isEmpty else { return }
        MainUndo.register(.trash(String(localized: "Move Backup to Trash"), items: trashed) { [weak self] _ in
            guard let self else { return }
            loadBackups()
            open(.backups)
        })
    }

    private func trash(_ backup: Backup) {
        for url in [backup.zip, backup.addonList].compactMap({ $0 }) { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
    }

    /// Backs up on the schedule in Settings, when the newest backup is old enough.
    func backUpIfDue() async {
        guard let days = prefs.backupSchedule.days, isReady, !installed.isEmpty else { return }
        loadBackups()
        let newest = backups.first { $0.kind == .snapshot }?.date ?? .distantPast
        if Date.now.timeIntervalSince(newest) >= days * 86_400 - 3_600 { await backUp() }
    }

    struct RestoreOptions: Equatable {
        /// SavedVariables and the settings files (or AddOns folders, for an initial backup).
        var files = true
        /// Install addons on the backup's list that aren't installed.
        var reinstallMissing = true
        /// Move installed addons that aren't on the list to the Trash.
        var removeOthers = false
    }

    /// True while Elder Scrolls Online runs; it rewrites SavedVariables when it quits.
    var gameIsRunning: Bool { simulatesRunningGame ?? gameProcessRunning }

    /// Kept current from app launches and quits, so warnings and disabled buttons follow the game.
    private(set) var gameProcessRunning = false

    private func watchGame() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateGameRunning() }
            }
        }
        updateGameRunning()
    }

    private func updateGameRunning() {
        let apps = NSWorkspace.shared.runningApplications.map {
            (localizedName: $0.localizedName ?? "", bundleIdentifier: $0.bundleIdentifier ?? "")
        }
        // Wine/CrossOver: eso64.exe may not appear as an NSRunningApplication; scan command lines.
        let wine = ProcessCommandLines.all()
        let running = GameRunningMatcher.isGameRunning(macApps: apps, wineCommandLines: wine)
        if running != gameProcessRunning { gameProcessRunning = running }
    }

    /// Where a restore first saves what is there now, so a restore can itself be undone.
    var restoreSafetyFolder: URL { Store.directory.appending(path: "restore-safety", directoryHint: .isDirectory) }

    /// Puts backed-up files back into this game folder, saving what's there first.
    var backupRestore: BackupRestore { BackupRestore(gameFolder: gameFolderURL, safetyRoot: restoreSafetyFolder) }

    /// What a failed restore says: whether anything changed, and where what was there before is saved.
    static func restoreErrorText(_ failure: BackupRestore.Failure) -> String {
        switch failure {
        case .couldNotSaveFirst(let error):
            String(localized: "Nothing was restored: what you have now couldn't be saved first. \(error.localizedDescription)")
        case .stopped(let error, _):
            String(localized: "The restore stopped: \(error.localizedDescription). What you had before is saved under restore-safety.")
        case .notInBackup:
            String(localized: "Nothing was restored.")
        }
    }

    /// Restores a backup: its files (SavedVariables and settings, or AddOns folders for an initial
    /// backup), then the addons on its list. Saves the current state first.
    func restore(_ backup: Backup, options: RestoreOptions) async {
        guard backupBusy == nil else { return }
        guard !gameIsRunning else {
            backupError = "Quit Elder Scrolls Online first: it writes SavedVariables when it quits and would undo the restore."
            return
        }
        backupBusy = String(localized: "Saving what you have now…")
        backupError = nil
        defer { backupBusy = nil }
        let restoring = String(localized: "Restoring files…")
        do {
            // Without files to put back, this only saves what's there.
            let scope: BackupRestore.Scope = if options.files, let zip = backup.zip { .everything(from: zip) } else { .saveOnly }
            let result = try await backupRestore.run(scope, addonIDs: installed.map(\.id)) {
                await MainActor.run { self.backupBusy = restoring }
            }
            let restoredFiles = result.restored
            var changes: [Reversible] = []
            // A snapshot holds SavedVariables and settings, which the safety copy holds too. An initial backup's
            // AddOns folders aren't in the safety copy, so that part of a restore can't be undone.
            if restoredFiles > 0, backup.kind == .snapshot, let zip = backup.zip,
               let safety = MinionBackup.list(backupDir: result.safety, gameID: "before-restore").first?.zip {
                changes.append(restoreFilesChange(zip: zip, safety: safety))
            }
            await rescan()
            let list = Set(backup.addonIDs)
            var installedCount = 0, removed = 0
            if !list.isEmpty, options.reinstallMissing {
                let missing = list.filter { installed($0) == nil && catalogAddon($0) != nil }.sorted()
                for (n, id) in missing.enumerated() {
                    backupBusy = String(localized: "Installing \(n + 1) of \(missing.count)…")
                    if let change = await install(id, registeringUndo: false) { changes.append(change) }
                    if errors[id] == nil { installedCount += 1 }
                }
            }
            if !list.isEmpty, options.removeOthers {
                for addon in installed where !list.contains(addon.id) {
                    if let change = await remove(addon, registeringUndo: false) { changes.append(change) }
                    removed += 1
                }
            }
            if let all = Reversible.group(String(localized: "Restore Backup"), changes) { MainUndo.register(all) }
            let parts = [restoredFiles > 0 ? String(localized: "\(restoredFiles) files restored") : nil,
                         installedCount > 0 ? String(localized: "\(installedCount) addons installed") : nil,
                         removed > 0 ? String(localized: "\(removed) moved to the Trash") : nil].compactMap { $0 }
            backupMessage = parts.isEmpty ? String(localized: "Nothing needed restoring.") : parts.joined(separator: ", ") + "."
        } catch {
            backupError = Self.restoreErrorText(error)
        }
        loadBackups()
    }

    /// Undo puts back the files from the copy saved just before the restore; Redo restores the backup's files
    /// again. Each saves what is there first, like any restore. Files the restore added stay.
    private func restoreFilesChange(zip: URL, safety: URL) -> Reversible {
        let latestSafety = UndoBox(safety)
        func run(_ from: @escaping @MainActor () -> URL, undoing: Bool) -> @MainActor () async throws -> Void {
            { [weak self] in
                guard let self else { return }
                guard !gameIsRunning else { throw UndoProblem.gameRunning }
                do throws(BackupRestore.Failure) {
                    let result = try await backupRestore.run(.everything(from: from()), addonIDs: installed.map(\.id))
                    if !undoing, let saved = MinionBackup.list(backupDir: result.safety, gameID: "before-restore").first?.zip {
                        latestSafety.value = saved
                    }
                } catch {
                    throw UndoProblem.other(Self.restoreErrorText(error))
                }
                backupMessage = undoing ? String(localized: "Your files are back as they were before the restore.")
                    : String(localized: "The backup's files are restored again.")
                loadBackups()
                await rescan()
                await gameFolder.scan()
                await gameFolder.load()
            }
        }
        return Reversible(name: String(localized: "Restore Backup"),
                          undo: run({ latestSafety.value }, undoing: true),
                          redo: run({ zip }, undoing: false))
    }

    /// Opens Backups on one SavedVariables file: which backups hold it, and a button to put back just that file.
    func focusBackups(on file: String) {
        loadBackups()
        backupFocus = file
        backupsHoldingFocus = nil
        open(.backups)
        let zips = backups.compactMap { backup in backup.zip.map { (backup.id, $0) } }
        Task {
            let holding = await Task.detached {
                Set(zips.filter { MinionBackup.files(in: $0.1).contains("SavedVariables/\(file)") }.map(\.0))
            }.value
            if backupFocus == file { backupsHoldingFocus = holding }
        }
    }

    /// Puts back one SavedVariables file from a backup, leaving every other file as it is. Saves the current
    /// state first, like a full restore, and refuses while the game runs.
    func restoreFile(_ name: String, from backup: Backup) async {
        guard backupBusy == nil, let zip = backup.zip else { return }
        guard !gameIsRunning else {
            backupError = String(localized: "Quit Elder Scrolls Online first: it writes SavedVariables when it quits and would undo the restore.")
            return
        }
        backupBusy = String(localized: "Saving what you have now…")
        backupError = nil
        backupMessage = nil
        defer { backupBusy = nil }
        let restoring = String(localized: "Restoring \(name)…")
        let url = gameFolderURL.appending(path: "SavedVariables/\(name)")
        let before = try? Data(contentsOf: url)
        do {
            _ = try await backupRestore.run(.file("SavedVariables/\(name)", from: zip), addonIDs: installed.map(\.id)) {
                await MainActor.run { self.backupBusy = restoring }
            }
            if let before, let after = try? Data(contentsOf: url), before != after {
                MainUndo.register(.files(String(localized: "Restore File"), before: [url: before], after: [url: after],
                                         gameRunning: { [weak self] in self?.gameIsRunning ?? false }) { [weak self] _ in
                    guard let self else { return }
                    loadBackups()
                    await gameFolder.scan()
                    await gameFolder.load()
                })
            }
            backupMessage = String(localized: "\(name) is back from the backup of \(backup.name). Your other files are as they were.")
            backupFocus = nil
            backupsHoldingFocus = nil
        } catch .notInBackup {
            backupError = String(localized: "That backup doesn't have \(name). Nothing was changed.")
            return
        } catch {
            backupError = Self.restoreErrorText(error)
        }
        loadBackups()
        // Problems reads the file again, so a damaged-file finding goes once the file is whole.
        await gameFolder.scan()
        await gameFolder.load()
    }

    // MARK: Ratings

    func rating(_ id: Int) -> Rating? { state.ratings[id] }

    /// Thumbs up, down, or neither. Down also takes the addon out of suggestions and search results.
    func setRating(_ id: Int, _ rating: Rating?) {
        let was = state.ratings[id]
        guard was != rating else { return }
        state.ratings[id] = rating
        registerUndo(String(localized: "Rating")) { $0.setRating(id, was) }
        if rating == .down { searchResults.removeAll { $0.addon.id == id } }
        save()
    }

    var disliked: Set<Int> { Set(state.ratings.filter { $0.value == .down }.keys) }

    /// What the player rated, by name, for prompts.
    var taste: Taste {
        func names(_ r: Rating) -> [String] {
            state.ratings.filter { $0.value == r }.keys.compactMap { catalogAddon($0).map { Usage.shortName($0.name) } }.sorted()
        }
        return Taste(liked: names(.up), disliked: names(.down))
    }

    // MARK: Versions

    /// Archived releases by addon, newest first, from its ESOUI page.
    private(set) var archives: [Int: [ArchivedVersion]] = [:]
    /// Test runs install archived versions from local zips: aid -> file.
    private var localArchives: [Int: URL] = [:]

    func loadVersions(_ id: Int) async throws -> [ArchivedVersion] {
        if let known = archives[id] { return known }
        guard !offline else { return [] }
        let list = try await ESOUIArchive.versions(for: id)
        archives[id] = list
        return list
    }

    private func archiveURL(id: Int, aid: Int) -> URL {
        localArchives[aid] ?? ESOUIArchive.downloadURL(id: id, aid: aid)
    }

    func setSampleArchives(_ list: [ArchivedVersion], for id: Int, files: [Int: URL]) {
        archives[id] = list
        localArchives.merge(files) { _, new in new }
    }

    // MARK: AI search

    var searchQuery = ""
    private(set) var searchResults: [(addon: CatalogAddon, reason: String)] = []
    private(set) var searchStage: String?
    var searchError: String?
    private(set) var searchedFor: String?

    /// Finds catalog addons for a request in plain words: the AI picks keywords and categories, the
    /// catalog is filtered by them, then the AI chooses the best matches, steered by thumbs up and down.
    func aiSearch(_ query: String) async {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, searchStage == nil, !catalog.isEmpty else { return }
        searchError = nil
        searchResults = []
        searchedFor = query
        defer { searchStage = nil }
        let client = AIClient(config: prefs.aiConfig)
        do {
            searchStage = String(localized: "Working out what to look for…")
            let plan = AddonSearch.parsePlan(
                try await client.complete(system: AIPrompts.recommendSystem, prompt: AddonSearch.keywordPrompt(query, categories: categories)),
                query: query)
            var found = AddonSearch.candidates(catalog: catalog, plan: plan, blurbs: blurbs, excluded: disliked)
            guard !found.isEmpty else { throw AIError.empty }
            searchStage = String(localized: "Reading \(found.count) addons…")
            await loadBlurbs(found.map(\.id))
            // With descriptions in hand, score again so description matches count.
            found = AddonSearch.candidates(catalog: catalog, plan: plan, blurbs: blurbs, excluded: disliked)
            let titles = Dictionary(categories.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
            let entries = found.map { c in
                AddonRecommender.Entry(id: c.id, name: c.name, category: titles[c.categoryID] ?? "Other",
                                       blurb: blurbs[c.id] ?? "", monthly: c.downloadsMonthly)
            }
            searchStage = String(localized: "Choosing the best matches…")
            let answer = try await client.complete(system: AIPrompts.recommendSystem,
                                                   prompt: AddonSearch.pickPrompt(query, candidates: entries,
                                                                                  installed: Set(installed.map(\.id)), taste: taste))
            let picks = AddonRecommender.parse(answer, candidates: Set(found.map(\.id)), limit: AddonSearch.maxResults)
            guard !picks.isEmpty else { throw AIError.empty }
            searchResults = picks.compactMap { p in catalogAddon(p.id).map { ($0, p.reason) } }
        } catch AIError.empty {
            searchError = String(localized: "Nothing in the catalog matched. Try other words.")
        } catch {
            if let message = AIError.userMessage(error) { searchError = message }
        }
    }

    func clearSearch() {
        searchQuery = ""
        searchResults = []
        searchError = nil
        searchedFor = nil
    }

    /// Snapshot mode shows search results without asking a model.
    func setSampleSearch(_ query: String, _ picks: [AddonSuggestion]) {
        searchQuery = query
        searchedFor = query
        searchResults = picks.compactMap { p in catalogAddon(p.id).map { ($0, p.reason) } }
    }

    // MARK: Suggestions

    /// Saved suggestions still worth showing: in the catalog and not installed since.
    var suggestions: [(addon: CatalogAddon, reason: String)] {
        state.suggestions.compactMap { s in
            guard installed(s.id) == nil, rating(s.id) != .down, let addon = catalogAddon(s.id) else { return nil }
            return (addon, s.reason)
        }
    }

    var suggestionsDate: Date? { state.suggestionsDate }

    /// Suggestions are a week old, or there are none: the Overview asks again on its own.
    var suggestionsStale: Bool {
        guard let date = state.suggestionsDate else { return true }
        return Date.now.timeIntervalSince(date) > 7 * 86_400 || suggestions.isEmpty
    }

    /// Asks the AI which uninstalled addons would add something to what is installed.
    func suggestAddons() async {
        guard !isSuggesting, !catalog.isEmpty else { return }
        isSuggesting = true
        suggestError = nil
        defer { isSuggesting = false }
        await waitUntilReady()
        guard hasScanned, !installed.isEmpty else {
            suggestError = scanError ?? String(localized: "No installed addons to base suggestions on yet.")
            return
        }
        // Any catalog entry that installs into a folder already on disk is a fork or variant of something installed.
        let onDisk = Set(installed.flatMap(\.record.dirs) + unmatched.map(\.folder))
        let candidates = AddonRecommender.candidates(catalog: catalog, installed: Set(installed.map(\.id)).union(disliked),
                                                     folders: onDisk)
        // Installed addons describe themselves in their manifest when they can; the rest come from ESOUI.
        let ownWords = Dictionary(installed.compactMap { a in a.manifest?.description.map { (a.id, $0) } }, uniquingKeysWith: { a, _ in a })
        await loadBlurbs(installed.map(\.id).filter { ownWords[$0] == nil } + candidates.map(\.id))
        let titles = Dictionary(categories.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        let have = installed.map { a in
            AddonRecommender.Entry(id: a.id, name: Usage.shortName(a.catalog.name), category: titles[a.catalog.categoryID] ?? "Other",
                                   blurb: ownWords[a.id].map { AddonRecommender.blurb($0) } ?? blurbs[a.id] ?? "")
        }
        let offer = candidates.map { c in
            AddonRecommender.Entry(id: c.id, name: c.name, category: titles[c.categoryID] ?? "Other",
                                   blurb: blurbs[c.id] ?? "", monthly: c.downloadsMonthly)
        }
        let prompt = AddonRecommender.prompt(installed: have, candidates: offer, taste: taste)
        do {
            let answer = try await AIClient(config: prefs.aiConfig).complete(system: AIPrompts.recommendSystem, prompt: prompt)
            let picks = AddonRecommender.parse(answer, candidates: Set(candidates.map(\.id)))
            guard !picks.isEmpty else { throw AIError.empty }
            state.suggestions = picks
            state.suggestionsDate = .now
            save()
        } catch AIError.empty {
            suggestError = "\(aiSource) didn't name any of the candidates. Try again, or pick another model."
        } catch {
            suggestError = error.localizedDescription
        }
    }

    /// Fills `blurbs` for these ids from ESOUI, a few batched requests; offline runs use loaded details.
    func loadBlurbs(_ ids: [Int]) async {
        let missing = Array(Set(ids.filter { blurbs[$0] == nil }))
        guard !missing.isEmpty else { return }
        var fetched: [AddonDetails] = missing.compactMap { details[$0] }
        if !offline, let more = try? await client.details(for: missing.filter { details[$0] == nil }) { fetched += more }
        for d in fetched {
            details[d.id] = d
            blurbs[d.id] = AddonRecommender.blurb(d.description)
        }
        Store.saveBlurbs(blurbs)
    }

    /// Snapshot mode shows a finished summary.
    func setSampleSummary(_ text: String, for id: Int) { summaries[id] = text }

    /// Snapshot mode shows suggestions without asking a model.
    func setSampleSuggestions(_ suggestions: [AddonSuggestion]) {
        state.suggestions = suggestions
        state.suggestionsDate = .now.addingTimeInterval(-3_600)
    }

    // MARK: Minion

    /// Takes the install records from the Java Minion, once.
    func importFromMinionIfNeeded(force: Bool = false) {
        guard force || !state.importedFromMinion || !state.importedMinionHistory, let game = MinionImport.read() else { return }
        for (id, record) in game.records where state.records[id]?.version == nil {
            state.records[id] = record
        }
        state.importedFromMinion = true
        // Minion's auto-update log becomes the start of the history, once.
        if !state.importedMinionHistory || force {
            state.history.removeAll(where: \.fromMinion)
            state.record(game.history)
            state.importedMinionHistory = true
        }
        if UserDefaults.standard.string(forKey: "addons.path") == nil, let path = game.addonPath,
           FileManager.default.fileExists(atPath: path) {
            addonsFolder = URL(fileURLWithPath: path, isDirectory: true)
        }
        save()
        Task { await rescan() }
    }

    // MARK: Seed and test support

    func load(catalog: [CatalogAddon], categories: [AddonCategory], details: [Int: AddonDetails], records: [Int: InstallRecord],
              history: [HistoryEvent] = []) async {
        self.catalog = catalog
        self.categories = categories
        self.details = details
        self.catalogDate = .now.addingTimeInterval(-120)
        state.records = records
        state.history = []
        state.record(history)
        await rescan()
    }

    private func save() { Store.saveState(state) }
}

/// The standard ESO AddOns folders.
enum AddonsLocation {
    static var documents: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "Documents/Elder Scrolls Online") }
    static var live: URL { documents.appending(path: "live/AddOns", directoryHint: .isDirectory) }
    static var pts: URL { documents.appending(path: "pts/AddOns", directoryHint: .isDirectory) }
}

extension AppModel {
    /// Edit › Undo for a change in the main window (a rating, Ignore Updates, the Overview's layout). The
    /// handler makes the opposite change through the same function, which registers Redo in turn.
    func registerUndo(_ name: String, _ undo: @escaping @MainActor (AppModel) -> Void) {
        guard let undoManager = MainUndo.manager else { return }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { undo(model) }
        }
        undoManager.setActionName(name)
    }
}

/// An undo or redo that couldn't run, for the main window's alert.
struct UndoFailure: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}
