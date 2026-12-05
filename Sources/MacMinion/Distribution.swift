import Foundation

/// How this binary was built. Direct builds keep Sparkle and free filesystem access.
/// App Store builds (`MACMINION_APP_STORE=1` / `build.sh --app-store`) are sandboxed and update through the store.
enum AppDistribution {
    static var isAppStore: Bool {
        #if APP_STORE
        true
        #else
        false
        #endif
    }

    /// Support URL shown only outside the Mac App Store (Buy Me a Coffee). MAS builds use StoreKit tips instead.
    static let buyMeACoffee = URL(string: "https://www.buymeacoffee.com/lewisvavasw")!

    /// Privacy policy on the docs site (required for App Store Connect).
    static var privacyPolicy: URL { Docs.privacy }
}
