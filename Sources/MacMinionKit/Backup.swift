import Foundation

/// One backup in Minion's layout:
///   <backup-dir>/minion-backups/<game id>/<yyyy-MM-dd>.zip          settings and SavedVariables
///   <backup-dir>/minion-backups/<game id>/<yyyy-MM-dd>-addons.txt   installed ESOUI ids: "7,57,1360,"
///   <backup-dir>/initial-backup/<game id>.zip                        the whole AddOns folder, made once
/// Zip entries are absolute paths with a leading slash. MacMinion reads and writes the same files, so
/// either app can restore the other's backups.
public struct Backup: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable { case snapshot, initial }

    public var id: String { zip?.path ?? addonList?.path ?? name }
    public let kind: Kind
    /// "2026-09-14", or "Initial" for the initial backup.
    public let name: String
    public let date: Date?
    public let zip: URL?
    public let addonList: URL?
    public let bytes: Int64

    public var addonIDs: [Int] { addonList.map(MinionBackup.readAddonList) ?? [] }
}

public enum MinionBackup {
    public static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// `<backup-dir>/minion-backups/<game id>`.
    public static func snapshotFolder(backupDir: URL, gameID: String) -> URL {
        backupDir.appending(path: "minion-backups/\(gameID)", directoryHint: .isDirectory)
    }

    public static func initialZip(backupDir: URL, gameID: String) -> URL {
        backupDir.appending(path: "initial-backup/\(gameID).zip")
    }

    /// Snapshots newest first, then the initial backup.
    public static func list(backupDir: URL, gameID: String) -> [Backup] {
        let fm = FileManager.default
        let folder = snapshotFolder(backupDir: backupDir, gameID: gameID)
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        var days = Set<String>()
        for name in names {
            if name.hasSuffix("-addons.txt") { days.insert(String(name.dropLast("-addons.txt".count))) }
            else if name.hasSuffix(".zip") { days.insert(String(name.dropLast(4))) }
        }
        var out: [Backup] = days.compactMap { day in
            guard let date = dayFormat.date(from: day) else { return nil }
            let zip = folder.appending(path: "\(day).zip")
            let list = folder.appending(path: "\(day)-addons.txt")
            let hasZip = fm.fileExists(atPath: zip.path), hasList = fm.fileExists(atPath: list.path)
            return Backup(kind: .snapshot, name: day, date: date, zip: hasZip ? zip : nil, addonList: hasList ? list : nil,
                          bytes: hasZip ? size(zip) : 0)
        }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        let initial = initialZip(backupDir: backupDir, gameID: gameID)
        if fm.fileExists(atPath: initial.path) {
            let date = (try? initial.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            out.append(Backup(kind: .initial, name: "Initial", date: date, zip: initial, addonList: nil, bytes: size(initial)))
        }
        return out
    }

    static func size(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    /// "7,57,1360," -> [7, 57, 1360].
    public static func readAddonList(_ url: URL) -> [Int] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).compactMap { Int($0) }
    }

    /// Minion's rule for what a snapshot holds, relative to the game folder (`.../live`):
    /// AddOnSettings.txt*, UserSettings.txt*, MachineSettings.txt*, and everything under SavedVariables.
    public static func belongsInSnapshot(_ relative: String) -> Bool {
        relative.hasPrefix("SavedVariables/")
            || (!relative.contains("/") && (relative.hasPrefix("AddOnSettings.txt") || relative.hasPrefix("UserSettings.txt")
                                              || relative.hasPrefix("MachineSettings.txt")))
    }

    /// Writes today's snapshot (replacing one from earlier today, as Minion does) and its addon list.
    @discardableResult
    public static func create(gameFolder: URL, addonIDs: [Int], backupDir: URL, gameID: String, date: Date = .now) throws -> Backup {
        let fm = FileManager.default
        let folder = snapshotFolder(backupDir: backupDir, gameID: gameID)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let day = dayFormat.string(from: date)
        var entries: [ZipWriter.Entry] = []
        let base = gameFolder.standardizedFileURL.path
        if let walker = fm.enumerator(at: gameFolder, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey]) {
            for case let url as URL in walker {
                let path = url.standardizedFileURL.path
                guard path.hasPrefix(base + "/") else { continue }
                let relative = String(path.dropFirst(base.count + 1))
                // Don't walk AddOns: thousands of files, none of them backed up here.
                if relative == "AddOns" || relative == "Logs" || relative == "Screenshots" { walker.skipDescendants(); continue }
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
                guard values?.isRegularFile == true, belongsInSnapshot(relative), let data = try? Data(contentsOf: url) else { continue }
                entries.append(.init(name: path, data: data, modified: values?.contentModificationDate ?? date))
            }
        }
        let zip = folder.appending(path: "\(day).zip")
        try ZipWriter.write(entries.sorted { $0.name < $1.name }, to: zip)
        let list = folder.appending(path: "\(day)-addons.txt")
        try addonIDs.map { "\($0)," }.joined().write(to: list, atomically: true, encoding: .utf8)
        return Backup(kind: .snapshot, name: day, date: dayFormat.date(from: day), zip: zip, addonList: list, bytes: size(zip))
    }

    /// "2026-11-08 16.53.07": the name of one restore's safety folder.
    public static let restoreStamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f
    }()

    /// Saves what is there before a restore, in a folder of its own under `root` named for the moment
    /// it ran, so a second restore the same day can't replace the first one's copy. Moves all but the
    /// newest `keep` of these folders to the Trash. Returns the new folder.
    @discardableResult
    public static func saveBeforeRestore(gameFolder: URL, addonIDs: [Int], root: URL, date: Date = .now, keep: Int = 10) throws -> URL {
        let fm = FileManager.default
        let stamp = restoreStamp.string(from: date)
        var folder = root.appending(path: stamp, directoryHint: .isDirectory)
        var n = 2
        while fm.fileExists(atPath: folder.path) {
            folder = root.appending(path: "\(stamp) \(n)", directoryHint: .isDirectory)
            n += 1
        }
        try create(gameFolder: gameFolder, addonIDs: addonIDs, backupDir: folder, gameID: "before-restore", date: date)
        let saved = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
            .filter { restoreStamp.date(from: String($0.prefix(19))) != nil }
            .sorted(by: >)
        for old in saved.dropFirst(max(keep, 1)) { try? fm.trashItem(at: root.appending(path: old), resultingItemURL: nil) }
        return folder
    }

    /// Unpacks a backup zip and maps each file back into `gameFolder`, wherever the backup was made
    /// (another Mac, another user, live or PTS): the path is taken from "AddOns", "SavedVariables",
    /// or a top-level settings file onward. Returns files ready to copy: (unpacked file, destination).
    public static func unpack(_ zip: URL, into work: URL, gameFolder: URL) throws -> [(source: URL, destination: URL)] {
        let fm = FileManager.default
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        do {
            try ZipReader.unzip(zip, to: work)
        } catch {
            throw BackupError.unzip
        }
        var out: [(URL, URL)] = []
        guard let walker = fm.enumerator(at: work, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        for case let url as URL in walker {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  let relative = relativeToGame(url.standardizedFileURL.path.dropFirst(work.standardizedFileURL.path.count + 1)),
                  let destination = try? destination(in: gameFolder, relative: relative)
            else { continue }
            out.append((url, destination))
        }
        return out
    }

    /// The entries of a zip, as stored ("Users/me/…/SavedVariables/X.lua"); empty when it can't be read.
    static func entries(_ zip: URL) -> [String] {
        (try? ZipReader.entries(in: zip)) ?? []
    }

    /// The files a backup holds, as paths under the game folder: "SavedVariables/X.lua", "AddOnSettings.txt".
    public static func files(in zip: URL) -> Set<String> {
        Set(entries(zip).compactMap { relativeToGame(Substring($0)) })
    }

    /// Unpacks only `relative` ("SavedVariables/X.lua") from a backup zip into `work`, for putting back one file.
    /// Returns the unpacked file, or nil when the backup doesn't hold it.
    public static func unpack(_ relative: String, from zip: URL, into work: URL) throws -> URL? {
        guard let entry = entries(zip).first(where: { relativeToGame(Substring($0)) == relative }) else { return nil }
        do {
            return try ZipReader.unzip(entry, from: zip, to: work)
        } catch {
            throw BackupError.unzip
        }
    }

    /// "Users/me/Documents/Elder Scrolls Online/live/SavedVariables/X.lua" -> "SavedVariables/X.lua".
    static func relativeToGame(_ path: Substring) -> String? {
        let parts = path.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !parts.isEmpty, !parts.contains(".."), !parts.contains("") else { return nil }
        if let i = parts.lastIndex(where: { $0 == "SavedVariables" || $0 == "AddOns" }), i < parts.count - 1 {
            let relative = parts[i...].joined(separator: "/")
            return relative.split(separator: "/").contains("..") ? nil : relative
        }
        if let last = parts.last, last.hasPrefix("AddOnSettings.txt") || last.hasPrefix("UserSettings.txt")
            || last.hasPrefix("MachineSettings.txt"), last == (last as NSString).lastPathComponent {
            return last
        }
        return nil
    }

    /// A restore destination that stays under `gameFolder` (rejects `..` remaps).
    public static func destination(in gameFolder: URL, relative: String) throws -> URL {
        let parts = relative.split(separator: "/").map(String.init)
        guard !parts.isEmpty, !parts.contains(".."), !parts.contains("."), !parts.contains("") else {
            throw BackupError.unzip
        }
        let base = gameFolder.resolvingSymlinksInPath().standardizedFileURL
        let dest = base.appending(path: relative).standardizedFileURL
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard dest.path == base.path || dest.path.hasPrefix(prefix) else { throw BackupError.unzip }
        return dest
    }
}

public enum BackupError: LocalizedError {
    case unzip
    public var errorDescription: String? { String(localized: "The backup couldn't be unpacked.", bundle: .kit) }
}
