import Foundation
import CoreGraphics
import MacMinionKit
import UserNotifications

/// How often MacMinion checks ESOUI on its own.
enum CheckInterval: Int, CaseIterable, Identifiable {
    case halfHour = 30, hour = 60, threeHours = 180, sixHours = 360, twelveHours = 720, day = 1_440

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .halfHour: String(localized: "Every 30 Minutes")
        case .hour: String(localized: "Every Hour")
        case .threeHours: String(localized: "Every 3 Hours")
        case .sixHours: String(localized: "Every 6 Hours")
        case .twelveHours: String(localized: "Every 12 Hours")
        case .day: String(localized: "Once a Day")
        }
    }
}

/// How Installed and Find More show their addons.
enum BrowseLayout: String, CaseIterable, Identifiable {
    case grid, list

    var id: String { rawValue }
    var title: String { self == .grid ? String(localized: "Grid") : String(localized: "List") }
    var symbol: String { self == .grid ? "square.grid.2x2" : "list.bullet" }
}

/// The size of one bento cell. Wide and large cards span two.
enum CardSize: String, CaseIterable, Identifiable {
    case compact, regular, large

    var id: String { rawValue }
    var title: String {
        switch self {
        case .compact: String(localized: "Compact")
        case .regular: String(localized: "Regular")
        case .large: String(localized: "Large")
        }
    }

    /// The narrowest a one-cell card gets; the grid fits as many columns as it can.
    var minWidth: CGFloat {
        switch self {
        case .compact: 168
        case .regular: 208
        case .large: 256
        }
    }

    var cellHeight: CGFloat {
        switch self {
        case .compact: 96
        case .regular: 112
        case .large: 132
        }
    }
}

/// How often MacMinion backs up settings and SavedVariables on its own.
enum BackupSchedule: String, CaseIterable, Identifiable {
    case off, daily, weekly

    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: String(localized: "Never")
        case .daily: String(localized: "Every Day")
        case .weekly: String(localized: "Every Week")
        }
    }

    var days: Double? {
        switch self {
        case .off: nil
        case .daily: 1
        case .weekly: 7
        }
    }
}

/// The sections of the Overview, in their default order.
enum OverviewSection: String, CaseIterable, Identifiable {
    case banner, libraries, stats, recommended, search, history, activity, popular

    var id: String { rawValue }

    var title: String {
        switch self {
        case .banner: String(localized: "Status Banner")
        case .libraries: String(localized: "Libraries for Installed Addons")
        case .stats: String(localized: "At a Glance")
        case .recommended: String(localized: "Recommended for You")
        case .search: String(localized: "AI Search")
        case .history: String(localized: "Updates Installed & By Category")
        case .activity: String(localized: "Recent Activity & Updated Most Often")
        case .popular: String(localized: "Popular This Month")
        }
    }

    var symbol: String {
        switch self {
        case .banner: "rectangle.inset.filled"
        case .libraries: "books.vertical"
        case .stats: "square.grid.3x2"
        case .recommended: "sparkles"
        case .search: "sparkle.magnifyingglass"
        case .history: "chart.bar.xaxis"
        case .activity: "clock.arrow.circlepath"
        case .popular: "flame"
        }
    }

    /// When a visible section still stays out of sight.
    var note: String? {
        switch self {
        case .libraries: String(localized: "Only while a library is missing")
        case .recommended: String(localized: "While an AI provider is set, or when ESO Mac Minion is not installed")
        case .search: String(localized: "Only while an AI provider is set")
        default: nil
        }
    }
}

/// Settings people change in the Settings window. Saved to UserDefaults (API keys to the
/// Keychain), except in test and snapshot runs, which keep everything in memory.
@Observable
final class Preferences {
    private static var persists: Bool { !Store.isOverridden }
    private static let defaults = UserDefaults.standard

    // Updates
    var checkAutomatically: Bool { didSet { Self.save(checkAutomatically, "updates.check") } }
    var checkInterval: CheckInterval { didSet { Self.save(checkInterval.rawValue, "updates.interval") } }
    var autoUpdate: Bool { didSet { Self.save(autoUpdate, "updates.auto") } }
    var concurrentUpdates: Int { didSet { Self.save(concurrentUpdates, "updates.concurrent") } }
    var notifyUpdates: Bool {
        didSet {
            Self.save(notifyUpdates, "updates.notify")
            if notifyUpdates { Notifier.requestPermission() }
        }
    }

    // General
    var showMenuBarItem: Bool { didSet { Self.save(showMenuBarItem, "app.menuBar") } }
    /// The app Game Folder files open in. Empty opens each file in its default app.
    var editorPath: String { didSet { Self.save(editorPath, "files.editor") } }

    var editorURL: URL? { editorPath.isEmpty ? nil : URL(fileURLWithPath: editorPath) }

    // Backups
    /// The folder Minion keeps backups in (holds minion-backups/ and initial-backup/).
    var backupDir: String { didSet { Self.save(backupDir, "backup.dir") } }
    /// Minion's name for this game install, "ESO-1"; backups go in minion-backups/<id>.
    var backupGameID: String { didSet { Self.save(backupGameID, "backup.gameID") } }
    var backupSchedule: BackupSchedule { didSet { Self.save(backupSchedule.rawValue, "backup.schedule") } }
    /// Snapshots to keep; older ones go to the Trash. 0 keeps every one.
    var backupsToKeep: Int { didSet { Self.save(backupsToKeep, "backup.keep") } }

    var backupFolder: URL { URL(fileURLWithPath: (backupDir as NSString).expandingTildeInPath, isDirectory: true) }

    // Overview
    /// Every section, in the order the Overview shows them.
    var overviewOrder: [OverviewSection] { didSet { Self.save(overviewOrder.map(\.rawValue), "overview.order") } }
    var overviewHidden: Set<OverviewSection> { didSet { Self.save(overviewHidden.map(\.rawValue).sorted(), "overview.hidden") } }

    var visibleOverview: [OverviewSection] { overviewOrder.filter { !overviewHidden.contains($0) } }

    func moveOverview(_ section: OverviewSection, by offset: Int) {
        guard let i = overviewOrder.firstIndex(of: section) else { return }
        let j = min(max(i + offset, 0), overviewOrder.count - 1)
        guard i != j else { return }
        overviewOrder.remove(at: i)
        overviewOrder.insert(section, at: j)
    }

    func moveOverview(from source: IndexSet, to destination: Int) {
        overviewOrder.move(fromOffsets: source, toOffset: destination)
    }

    func setOverview(_ section: OverviewSection, visible: Bool) {
        if visible { overviewHidden.remove(section) } else { overviewHidden.insert(section) }
    }

    func resetOverview() {
        overviewOrder = OverviewSection.allCases
        overviewHidden = []
    }

    // Layout
    var installedLayout: BrowseLayout { didSet { Self.save(installedLayout.rawValue, "layout.installed") } }
    var findMoreLayout: BrowseLayout { didSet { Self.save(findMoreLayout.rawValue, "layout.findMore") } }
    var cardSize: CardSize { didSet { Self.save(cardSize.rawValue, "layout.cardSize") } }
    /// Addons with updates get wide cards at the top of Installed.
    var featureUpdates: Bool { didSet { Self.save(featureUpdates, "layout.featureUpdates") } }
    /// Libraries get their own section at the end of Installed.
    var groupLibraries: Bool { didSet { Self.save(groupLibraries, "layout.groupLibraries") } }
    /// The most popular results in Find More get large cards.
    var featurePopular: Bool { didSet { Self.save(featurePopular, "layout.featurePopular") } }
    var showThumbnails: Bool { didSet { Self.save(showThumbnails, "layout.thumbnails") } }
    /// Every addon on a character's page and in Compare: the game's own, and ones that keep nothing for them. Off keeps the graph calm.
    var showAllAddons: Bool { didSet { Self.save(showAllAddons, "explorer.showAllAddons") } }

    // AI
    var aiProvider: AIProvider { didSet { Self.save(aiProvider.rawValue, "ai.provider") } }
    var ollamaURL: String { didSet { Self.save(ollamaURL, "ai.ollama.url") } }
    var ollamaModel: String { didSet { Self.save(ollamaModel, "ai.ollama.model") } }
    var claudeModel: String { didSet { Self.save(claudeModel, "ai.claude.model") } }
    var openAIModel: String { didSet { Self.save(openAIModel, "ai.openai.model") } }
    /// Saved keys, read from the Keychain at launch. Change them with `saveKey` and `removeKey`.
    private(set) var claudeKey: String
    private(set) var openAIKey: String
    /// Last model lists fetched from each provider, for offline use. Model IDs only, never keys.
    var cachedModels: [AIProvider: [String]] {
        didSet { Self.save(Dictionary(uniqueKeysWithValues: cachedModels.map { ($0.key.rawValue, $0.value) }), "ai.models") }
    }
    var summarizeOnOpen: Bool { didSet { Self.save(summarizeOnOpen, "ai.summarizeOnOpen") } }
    /// Providers that may be sent saved values once you allow it each session (S-076); on unless turned off.
    var aiValuesOff: Set<String> { didSet { Self.save(Array(aiValuesOff).sorted(), "ai.values.off") } }
    /// Measured Ollama speeds on this Mac, by model, from Settings > AI > Benchmark.
    var modelSpeeds: [String: ModelSpeed] {
        didSet { if Self.persists, let data = try? JSONEncoder().encode(modelSpeeds) { Self.defaults.set(data, forKey: "ai.ollama.speeds") } }
    }

    init() {
        let d = Self.persists ? Self.defaults : UserDefaults(suiteName: "MacMinion-test-\(UUID().uuidString)")!
        checkAutomatically = d.object(forKey: "updates.check") as? Bool ?? d.object(forKey: "updates.hourly") as? Bool ?? true
        checkInterval = CheckInterval(rawValue: d.integer(forKey: "updates.interval")) ?? .day
        autoUpdate = d.bool(forKey: "updates.auto")
        concurrentUpdates = min(max(d.object(forKey: "updates.concurrent") as? Int ?? 2, 1), 4)
        notifyUpdates = d.bool(forKey: "updates.notify")
        showMenuBarItem = d.object(forKey: "app.menuBar") as? Bool ?? true
        editorPath = d.string(forKey: "files.editor") ?? ""
        // Backups default to where Minion keeps its own, so both apps share them.
        let minion = Self.persists ? MinionImport.read() : nil
        backupDir = d.string(forKey: "backup.dir")
            ?? (Self.persists ? minion?.backupDir ?? "~/.minion" : Store.directory.appending(path: "minion").path)
        backupGameID = d.string(forKey: "backup.gameID") ?? minion?.uniqueID ?? "ESO-1"
        backupSchedule = BackupSchedule(rawValue: d.string(forKey: "backup.schedule") ?? "") ?? .weekly
        backupsToKeep = d.object(forKey: "backup.keep") as? Int ?? 10
        // Saved order first; sections added in a later version join at their default place.
        let saved = (d.stringArray(forKey: "overview.order") ?? []).compactMap(OverviewSection.init(rawValue:))
        var order = saved
        for section in OverviewSection.allCases where !order.contains(section) {
            let before = OverviewSection.allCases.prefix { $0 != section }.last.flatMap { order.firstIndex(of: $0) }
            order.insert(section, at: before.map { $0 + 1 } ?? 0)
        }
        overviewOrder = order
        overviewHidden = Set((d.stringArray(forKey: "overview.hidden") ?? []).compactMap(OverviewSection.init(rawValue:)))
        installedLayout = BrowseLayout(rawValue: d.string(forKey: "layout.installed") ?? "") ?? .grid
        findMoreLayout = BrowseLayout(rawValue: d.string(forKey: "layout.findMore") ?? "") ?? .grid
        cardSize = CardSize(rawValue: d.string(forKey: "layout.cardSize") ?? "") ?? .regular
        featureUpdates = d.object(forKey: "layout.featureUpdates") as? Bool ?? true
        groupLibraries = d.object(forKey: "layout.groupLibraries") as? Bool ?? true
        featurePopular = d.object(forKey: "layout.featurePopular") as? Bool ?? true
        showThumbnails = d.object(forKey: "layout.thumbnails") as? Bool ?? true
        showAllAddons = d.bool(forKey: "explorer.showAllAddons")
        // First launch only: prefer Apple Intelligence when the system model is ready.
        // Test/snapshot suites keep ephemeral prefs on Off. Existing saved values (including Off) stay.
        if Self.persists, d.object(forKey: "ai.provider") == nil {
            aiProvider = AppleIntelligence.isAvailable ? .apple : .off
        } else {
            aiProvider = AIProvider(rawValue: d.string(forKey: "ai.provider") ?? "") ?? .off
        }
        ollamaURL = d.string(forKey: "ai.ollama.url") ?? AIConfig.defaultOllamaURL.absoluteString
        ollamaModel = d.string(forKey: "ai.ollama.model") ?? ""
        claudeModel = d.string(forKey: "ai.claude.model") ?? AnthropicProvider.defaultModelID
        openAIModel = d.string(forKey: "ai.openai.model") ?? OpenAIProvider.defaultModelID
        claudeKey = Self.persists ? (Self.keychain.key(for: .claude) ?? "") : ""
        openAIKey = Self.persists ? (Self.keychain.key(for: .openai) ?? "") : ""
        let models = d.dictionary(forKey: "ai.models") as? [String: [String]] ?? [:]
        cachedModels = Dictionary(uniqueKeysWithValues: models.compactMap { k, v in AIProvider(rawValue: k).map { ($0, v) } })
        summarizeOnOpen = d.bool(forKey: "ai.summarizeOnOpen")
        aiValuesOff = Set(d.stringArray(forKey: "ai.values.off") ?? [])
        modelSpeeds = d.data(forKey: "ai.ollama.speeds").flatMap { try? JSONDecoder().decode([String: ModelSpeed].self, from: $0) } ?? [:]
    }

    var aiConfig: AIConfig {
        AIConfig(provider: aiProvider,
                 ollamaURL: Self.safeOllamaURL(ollamaURL),
                 ollamaModel: ollamaModel,
                 claudeModel: claudeModel.trimmingCharacters(in: .whitespaces), claudeKey: claudeKey,
                 openAIModel: openAIModel.trimmingCharacters(in: .whitespaces), openAIKey: openAIKey)
    }

    /// Only http(s) to loopback or private LAN hosts. Blocks link-local / metadata-style targets.
    static func safeOllamaURL(_ raw: String) -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty
        else { return AIConfig.defaultOllamaURL }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" { return url }
        // Private IPv4: 10/8, 172.16-31/12, 192.168/16. Reject link-local 169.254/16.
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) {
            let a = parts[0], b = parts[1]
            if a == 10 { return url }
            if a == 172, (16...31).contains(b) { return url }
            if a == 192, b == 168 { return url }
            return AIConfig.defaultOllamaURL
        }
        // Non-IP hostnames (e.g. Mac Bonjour): allow only *.local on the LAN.
        if host.hasSuffix(".local") { return url }
        return AIConfig.defaultOllamaURL
    }

    private static let keychain = KeychainStore()

    func apiKey(for provider: AIProvider) -> String {
        switch provider {
        case .claude: claudeKey
        case .openai: openAIKey
        case .off, .apple, .ollama: ""
        }
    }

    /// Stores the key in the Keychain (in memory only in test runs). False when the Keychain refused it.
    @discardableResult
    func saveKey(_ key: String, for provider: AIProvider) -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard provider.needsKey, !key.isEmpty else { return false }
        if Self.persists, !Self.keychain.save(key, for: provider) { return false }
        setKey(key, for: provider)
        return true
    }

    func removeKey(for provider: AIProvider) {
        if Self.persists { Self.keychain.remove(for: provider) }
        setKey("", for: provider)
    }

    private func setKey(_ key: String, for provider: AIProvider) {
        switch provider {
        case .claude: claudeKey = key
        case .openai: openAIKey = key
        case .off, .apple, .ollama: break
        }
    }

    var aiEnabled: Bool { aiProvider != .off }

    /// Whether a provider may be asked to see saved values (after you allow it once per session).
    func allowsValues(_ provider: AIProvider) -> Bool { !aiValuesOff.contains(provider.rawValue) }

    func setAllowsValues(_ allowed: Bool, for provider: AIProvider) {
        if allowed { aiValuesOff.remove(provider.rawValue) } else { aiValuesOff.insert(provider.rawValue) }
    }

    private static func save(_ value: Any, _ key: String) {
        if persists { defaults.set(value, forKey: key) }
    }
}

/// "3 addon updates are ready" banners.
enum Notifier {
    static func requestPermission() {
        guard !Store.isOverridden else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func updatesReady(_ names: [String]) {
        guard !Store.isOverridden, !names.isEmpty else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "\(names.count) addon updates are ready")
        content.body = names.prefix(4).joined(separator: ", ") + (names.count > 4 ? ", " + String(localized: "and more") : "")
        let request = UNNotificationRequest(identifier: "updates", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
