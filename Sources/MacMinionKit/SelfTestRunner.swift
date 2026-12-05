import Foundation

/// One named block of self-test checks. The suite builds an ordered list; the
/// runner re-runs only groups that recorded a FAIL, once.
public struct SelfTestGroup {
    public let name: String
    public let body: @MainActor () async -> Void

    public init(name: String, body: @escaping @MainActor () async -> Void) {
        self.name = name
        self.body = body
    }
}

/// Final tallies after the first pass and any one-shot group retries.
public struct SelfTestRunResult: Sendable {
    public var checkCount: Int
    public var failures: Int
    public var groupsRetried: Int

    public init(checkCount: Int, failures: Int, groupsRetried: Int) {
        self.checkCount = checkCount
        self.failures = failures
        self.groupsRetried = groupsRetried
    }
}

/// Runs self-test groups once, then retries only groups that had a FAIL.
@MainActor
public enum SelfTestRunner {
    /// Session for the in-progress run. `check` calls `noteCheck` on it.
    public private(set) static var session: SelfTestSession?

    /// Records one PASS or FAIL against the active group (and the run totals).
    public static func noteCheck(ok: Bool) {
        session?.noteCheck(ok: ok)
    }

    /// Runs every group once. Re-runs only groups that recorded a failure, once.
    /// Prints `RETRY <name>` before each retry. SKIP/KNOWN alone do not retry.
    public static func run(_ groups: [SelfTestGroup]) async -> SelfTestRunResult {
        let session = SelfTestSession()
        Self.session = session
        defer { Self.session = nil }

        var stats: [(checks: Int, failures: Int)] = []
        stats.reserveCapacity(groups.count)

        for group in groups {
            session.beginGroup()
            await group.body()
            stats.append(session.endGroup())
        }

        var groupsRetried = 0
        for (index, group) in groups.enumerated() {
            guard stats[index].failures > 0 else { continue }
            groupsRetried += 1
            print("RETRY \(group.name)")
            session.subtract(checks: stats[index].checks, failures: stats[index].failures)
            session.beginGroup()
            await group.body()
            stats[index] = session.endGroup()
        }

        return SelfTestRunResult(
            checkCount: session.checkCount,
            failures: session.failures,
            groupsRetried: groupsRetried)
    }
}

/// Mutable counters for one `SelfTestRunner.run`.
@MainActor
public final class SelfTestSession {
    public private(set) var checkCount = 0
    public private(set) var failures = 0
    private var groupChecks = 0
    private var groupFailures = 0

    public func noteCheck(ok: Bool) {
        checkCount += 1
        groupChecks += 1
        if !ok {
            failures += 1
            groupFailures += 1
        }
    }

    fileprivate func beginGroup() {
        groupChecks = 0
        groupFailures = 0
    }

    fileprivate func endGroup() -> (checks: Int, failures: Int) {
        (groupChecks, groupFailures)
    }

    fileprivate func subtract(checks: Int, failures: Int) {
        checkCount -= checks
        self.failures -= failures
    }
}
