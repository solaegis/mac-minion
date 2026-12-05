import Foundation
import Testing
@testable import MacMinionKit

/// Failed-group retry: one full pass, then only groups that failed run again.
@Suite("Self-test group retry")
@MainActor
struct SelfTestRunnerTests {
    @Test("every group passes: no retry, tallies match the checks")
    func allPass() async {
        var ran: [String] = []
        let result = await SelfTestRunner.run([
            SelfTestGroup(name: "a") {
                ran.append("a")
                SelfTestRunner.noteCheck(ok: true)
                SelfTestRunner.noteCheck(ok: true)
            },
            SelfTestGroup(name: "b") {
                ran.append("b")
                SelfTestRunner.noteCheck(ok: true)
            },
        ])
        #expect(ran == ["a", "b"])
        #expect(result.checkCount == 3)
        #expect(result.failures == 0)
        #expect(result.groupsRetried == 0)
    }

    @Test("a failing group is retried once; a later pass replaces the failure")
    func failThenPass() async {
        var attempts = 0
        var ran: [String] = []
        let result = await SelfTestRunner.run([
            SelfTestGroup(name: "green") {
                ran.append("green")
                SelfTestRunner.noteCheck(ok: true)
            },
            SelfTestGroup(name: "flaky") {
                ran.append("flaky")
                attempts += 1
                SelfTestRunner.noteCheck(ok: attempts > 1)
            },
        ])
        #expect(ran == ["green", "flaky", "flaky"])
        #expect(attempts == 2)
        #expect(result.checkCount == 2)
        #expect(result.failures == 0)
        #expect(result.groupsRetried == 1)
    }

    @Test("a group that fails twice stays failed after one retry")
    func failTwice() async {
        var attempts = 0
        let result = await SelfTestRunner.run([
            SelfTestGroup(name: "bad") {
                attempts += 1
                SelfTestRunner.noteCheck(ok: false)
            },
        ])
        #expect(attempts == 2)
        #expect(result.checkCount == 1)
        #expect(result.failures == 1)
        #expect(result.groupsRetried == 1)
    }

    @Test("green groups are not re-run when another group fails")
    func skipGreenOnRetry() async {
        var ran: [String] = []
        let result = await SelfTestRunner.run([
            SelfTestGroup(name: "first") {
                ran.append("first")
                SelfTestRunner.noteCheck(ok: true)
            },
            SelfTestGroup(name: "second") {
                ran.append("second")
                SelfTestRunner.noteCheck(ok: false)
            },
            SelfTestGroup(name: "third") {
                ran.append("third")
                SelfTestRunner.noteCheck(ok: true)
            },
        ])
        #expect(ran == ["first", "second", "third", "second"])
        #expect(result.checkCount == 3)
        #expect(result.failures == 1)
        #expect(result.groupsRetried == 1)
    }

    @Test("a group with no FAIL is not retried even when it recorded checks")
    func noRetryWithoutFail() async {
        var ran = 0
        let result = await SelfTestRunner.run([
            SelfTestGroup(name: "ok") {
                ran += 1
                SelfTestRunner.noteCheck(ok: true)
            },
        ])
        #expect(ran == 1)
        #expect(result.groupsRetried == 0)
        #expect(result.failures == 0)
    }
}
