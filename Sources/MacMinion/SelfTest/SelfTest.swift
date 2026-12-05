import AppKit
import MacMinionKit

/// Self-test for agents: runs the app's real functions on the seeded /tmp store,
/// prints PASS or FAIL per check, and quits with exit code 0 or 1.
///   APP_STORE=/tmp/MacMinion-self ~/Applications/MacMinion.app/Contents/MacOS/MacMinion --selftest
/// (tools/selftest.sh does this.) Add a check for every story with logic, in its area's file in SelfTest/.
/// Runs behind the app in use (does not activate). Failed area groups retry once in-process.
@MainActor
enum SelfTest {
    static var requested: Bool { CommandLine.arguments.contains("--selftest") }
    /// May the app activate itself? Always outside a self-test run; never during `--selftest`.
    static var mayActivate: Bool { !requested }
    /// Read by AppDelegate.applicationWillTerminate.
    static var exitCode: Int32 = 0
    /// Keeps App Nap off for the whole run so background timers stay honest.
    private static var appNapOff: NSObjectProtocol?
    private static var started = false

    static func runIfRequested(model: AppModel) {
        guard requested, !started else { return }
        started = true
        // Print each line at once, so a crash keeps the lines before it.
        setvbuf(stdout, nil, _IOLBF, 0)
        guard Store.isOverridden else {
            print("SELFTEST refused: set APP_STORE to a folder in /tmp")
            finish(code: 1)
            return
        }
        // Behind another app, App Nap would stretch every timer the checks wait on.
        appNapOff = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical],
            reason: "MacMinion self-test")
        // The checks run on a /tmp store, so ESO being open for real doesn't block them.
        model.simulatesRunningGame = false
        Task {
            let groups: [SelfTestGroup] = [
                SelfTestGroup(name: "installs") { await installs(model) },
                SelfTestGroup(name: "ai") { await ai(model) },
                SelfTestGroup(name: "suggestions") { await suggestions(model) },
                SelfTestGroup(name: "libraries") { await libraries(model) },
                SelfTestGroup(name: "browse") { await browse(model) },
                SelfTestGroup(name: "backups") { await backups(model) },
                SelfTestGroup(name: "gameFolderScan") { await gameFolderScan(model) },
                SelfTestGroup(name: "inspector") { await inspector(model) },
                SelfTestGroup(name: "problems") { await problems(model) },
                SelfTestGroup(name: "space") { await space(model) },
                SelfTestGroup(name: "agentSV") { await agentSV(model) },
                SelfTestGroup(name: "readable") { await readable(model) },
                SelfTestGroup(name: "characterCards") { await characterCards(model) },
                SelfTestGroup(name: "connections") { await connections(model) },
                SelfTestGroup(name: "characters") { await characters(model) },
                SelfTestGroup(name: "askAndDiagnose") { await askAndDiagnose(model) },
                SelfTestGroup(name: "defaultAddonsAndChoices") { await defaultAddonsAndChoices(model) },
                SelfTestGroup(name: "creators") { await creators(model) },
                SelfTestGroup(name: "gameSettings") { await gameSettings(model) },
                SelfTestGroup(name: "accountsAndServers") { await accountsAndServers(model) },
                SelfTestGroup(name: "bigTable") { await bigTable(model) },
                SelfTestGroup(name: "tidy") { await tidy(model) },
                SelfTestGroup(name: "app") { await app(model) },
                SelfTestGroup(name: "appearance") { await appearance(model) },
                SelfTestGroup(name: "undo") { await undo(model) },
            ]
            let result = await SelfTestRunner.run(groups)
            // An open Clean Up alert refuses NSApp.terminate; clear it and let SwiftUI drop the sheet.
            model.gameFolder.pendingTrash = nil
            try? await Task.sleep(for: .milliseconds(200))
            var line = result.failures == 0
                ? "SELFTEST PASS \(result.checkCount) checks"
                : "SELFTEST FAIL \(result.failures) of \(result.checkCount) checks"
            if result.groupsRetried > 0 {
                line += " (\(result.groupsRetried) groups retried)"
            }
            print(line)
            finish(code: result.failures == 0 ? 0 : 1)
        }
    }

    static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        SelfTestRunner.noteCheck(ok: ok)
        print(ok ? "PASS \(name)" : "FAIL \(name)\(detail.isEmpty ? "" : ": \(detail)")")
    }

    /// Quits through NSApp.terminate, and closes sheets first: an open sheet refuses
    /// terminate. SwiftUI `.alert` is not always an `attachedSheet`, so fall back to
    /// `exit` if terminate does not tear the process down.
    static func finish(code: Int32) {
        exitCode = code
        if let token = appNapOff {
            ProcessInfo.processInfo.endActivity(token)
            appNapOff = nil
        }
        for window in NSApp.windows { if let sheet = window.attachedSheet { window.endSheet(sheet) } }
        NSApp.terminate(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(code) }
    }
}
