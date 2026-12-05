import CryptoKit
import Foundation

/// Downloads an addon zip, checks it, and swaps its folders into AddOns.
/// Nothing in AddOns changes until the zip is verified and unpacked.
public struct Installer: Sendable {
    public let addons: URL
    let session: URLSession

    public init(addons: URL, session: URLSession = .shared) {
        self.addons = addons
        self.session = session
    }

    /// Hosts allowed for catalog / archive downloads (exact or subdomain of these registrable names).
    public static let allowedDownloadHosts = ["esoui.com", "mmoui.com"]

    /// Installs and returns the record to save. With `stash`, the folders it replaces are kept there (for undo)
    /// instead of being deleted.
    public func install(_ details: AddonDetails, stash: URL? = nil) async throws -> InstallRecord {
        let work = FileManager.default.temporaryDirectory.appending(path: "MacMinion-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        try Self.assertSafeDownload(details.downloadURL)

        let data: Data
        if details.downloadURL.isFileURL {
            data = try Data(contentsOf: details.downloadURL)
        } else {
            var request = URLRequest(url: details.downloadURL, timeoutInterval: 120)
            request.setValue("MacMinion", forHTTPHeaderField: "User-Agent")
            // ESOUI's getfile (archived versions) sits behind Cloudflare: without a page Referer it
            // returns 403. Latest installs often use the MMOUI API URL and do not need this.
            if Self.isAllowedHost(details.downloadURL.host, of: "esoui.com") {
                request.setValue(Self.esouiReferer(for: details.downloadURL), forHTTPHeaderField: "Referer")
            }
            let (body, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw InstallError.download(http.statusCode)
            }
            data = body
        }
        let md5 = Self.md5(data)
        if !details.md5.isEmpty, md5 != details.md5 { throw InstallError.checksum }

        let zip = work.appending(path: "addon.zip")
        try data.write(to: zip)
        let unpacked = work.appending(path: "unpacked", directoryHint: .isDirectory)
        try Self.unzip(zip, to: unpacked)

        let dirs = try FileManager.default.contentsOfDirectory(atPath: unpacked.path).filter { name in
            var isDir: ObjCBool = false
            return InstallRecord.isAddonFolderName(name)
                && FileManager.default.fileExists(atPath: unpacked.appending(path: name).path, isDirectory: &isDir) && isDir.boolValue
        }.sorted()
        guard !dirs.isEmpty else { throw InstallError.empty }

        try swap(dirs, from: unpacked, backup: stash ?? work.appending(path: "old", directoryHint: .isDirectory))
        return InstallRecord(id: details.id, version: details.version, md5: md5, dirs: dirs)
    }

    /// Moves the current folders aside, moves the new ones in, and puts the old ones back if any step fails.
    func swap(_ dirs: [String], from source: URL, backup: URL) throws {
        let safe = dirs.filter(InstallRecord.isAddonFolderName)
        guard safe.count == dirs.count else { throw InstallError.empty }
        let fm = FileManager.default
        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
        try fm.createDirectory(at: addons, withIntermediateDirectories: true)
        var movedAside: [String] = []
        var movedIn: [String] = []
        do {
            for dir in safe where fm.fileExists(atPath: addons.appending(path: dir).path) {
                try fm.moveItem(at: addons.appending(path: dir), to: backup.appending(path: dir))
                movedAside.append(dir)
            }
            for dir in safe {
                try fm.moveItem(at: source.appending(path: dir), to: addons.appending(path: dir))
                movedIn.append(dir)
            }
        } catch {
            for dir in movedIn { try? fm.removeItem(at: addons.appending(path: dir)) }
            for dir in movedAside { try? fm.moveItem(at: backup.appending(path: dir), to: addons.appending(path: dir)) }
            throw error
        }
    }

    /// Moves the addon's folders to the Trash and says where each went. SavedVariables stay.
    @discardableResult
    public func remove(_ dirs: [String]) throws -> [TrashedItem] {
        var trashed: [TrashedItem] = []
        for dir in dirs where InstallRecord.isAddonFolderName(dir) {
            let url = addons.appending(path: dir)
            if FileManager.default.fileExists(atPath: url.path) {
                trashed.append(try TrashMove.trash(url))
            }
        }
        return trashed
    }

    public static func md5(_ data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Rejects non-HTTPS remote URLs, unknown hosts, and `file://` outside the temp directory (tests/seed).
    public static func assertSafeDownload(_ url: URL) throws {
        if url.isFileURL {
            let path = url.resolvingSymlinksInPath().standardizedFileURL.path
            let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
            let tmpPrefix = tmp.hasSuffix("/") ? tmp : tmp + "/"
            let slashTmp = "/tmp/"
            guard path.hasPrefix(tmpPrefix) || path.hasPrefix(slashTmp) || path == tmp || path == "/tmp" else {
                throw InstallError.unsafeURL
            }
            return
        }
        guard url.scheme?.lowercased() == "https" else { throw InstallError.unsafeURL }
        guard isAllowedDownloadHost(url.host) else { throw InstallError.unsafeURL }
    }

    public static func isAllowedDownloadHost(_ host: String?) -> Bool {
        allowedDownloadHosts.contains { isAllowedHost(host, of: $0) }
    }

    /// Exact host or a subdomain of `registrable` (rejects `esoui.com.evil.example`).
    public static func isAllowedHost(_ host: String?, of registrable: String) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        return host == registrable || host.hasSuffix("." + registrable)
    }

    /// The addon info page for an ESOUI getfile URL, so Cloudflare accepts the download.
    static func esouiReferer(for url: URL) -> String {
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "id" })?.value
            .flatMap(Int.init)
        if let id { return ESOUIArchive.pageURL(id).absoluteString }
        return "https://www.esoui.com/"
    }

    static func unzip(_ zip: URL, to dest: URL) throws {
        do {
            try ZipReader.unzip(zip, to: dest)
        } catch {
            throw InstallError.unzip
        }
    }
}

public enum InstallError: LocalizedError, Equatable {
    case download(Int), checksum, unzip, empty, companionMissing, unsafeURL

    public var errorDescription: String? {
        switch self {
        case .download(let code): String(localized: "The download failed (\(code)).", bundle: .kit)
        case .checksum: String(localized: "The download didn't match its checksum.", bundle: .kit)
        case .unzip: String(localized: "The zip couldn't be unpacked.", bundle: .kit)
        case .empty: String(localized: "The zip has no addon folders.", bundle: .kit)
        case .companionMissing: String(localized: "This MacMinion doesn't include a copy of ESO Mac Minion to install.", bundle: .kit)
        case .unsafeURL: String(localized: "That download address isn't allowed.", bundle: .kit)
        }
    }
}
