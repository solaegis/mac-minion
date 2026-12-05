import AppKit
import Foundation

/// Security-scoped bookmarks for folders outside the App Store sandbox (AddOns, backups).
/// Direct builds keep the path in UserDefaults and skip bookmark I/O.
enum SecurityScopedFolders {
    static let addonsKey = "addons.bookmark"
    static let backupKey = "backup.bookmark"

    private static var active: [String: URL] = [:]

    /// True when this build needs a user-granted folder (App Store sandbox).
    static var required: Bool { AppDistribution.isAppStore }

    /// Saves a security-scoped bookmark for a folder the user picked in an open panel.
    static func remember(_ url: URL, key: String) {
        guard required, !Store.isOverridden else { return }
        do {
            let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(data, forKey: key)
            activate(url, key: key)
        } catch {
            // Keep the path even when the bookmark fails; scan will surface the access error.
        }
    }

    /// Resolves and starts access for a saved bookmark. Returns nil when missing or stale beyond repair.
    @discardableResult
    static func access(key: String) -> URL? {
        guard required, !Store.isOverridden else { return nil }
        if let open = active[key] { return open }
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil,
                                 bookmarkDataIsStale: &stale)
        else { return nil }
        if stale { remember(url, key: key) }
        activate(url, key: key)
        return url
    }

    /// Whether a bookmark is already stored for this key.
    static func hasBookmark(_ key: String) -> Bool {
        guard required, !Store.isOverridden else { return true }
        return UserDefaults.standard.data(forKey: key) != nil
    }

    static func stop(key: String) {
        guard let url = active.removeValue(forKey: key) else { return }
        url.stopAccessingSecurityScopedResource()
    }

    static func stopAll() {
        for key in Array(active.keys) { stop(key: key) }
    }

    /// Opens a directory picker. On success returns the URL after remembering the bookmark for `key`.
    static func pickFolder(startingAt: URL?, prompt: String, key: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = startingAt
        panel.prompt = prompt
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        remember(url, key: key)
        return url
    }

    private static func activate(_ url: URL, key: String) {
        stop(key: key)
        _ = url.startAccessingSecurityScopedResource()
        active[key] = url
    }
}
