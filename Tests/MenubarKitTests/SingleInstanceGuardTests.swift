import XCTest
@testable import MenubarKit

// Single-instance guard regression for the open -n race causing SnapshotStore rotation rename/ENOENT.
// Also verify exit-before-launch ordering for Restart Now through these seams:
// Pure SingleInstanceGuard decisions: proceed or activateExistingAndExit.
// SelfRelauncher watcher command construction and execution order, waiting for the old PID before opening a replacement.
final class SingleInstanceGuardTests: XCTestCase {
    // MARK: Startup guard for processes with the same bundle identifier.

    /// No other instance allows startup.
    func testNoOtherInstanceProceeds() {
        XCTAssertEqual(SingleInstanceGuard.decide(runningPIDs: [400], selfPID: 400), .proceed)
        XCTAssertEqual(SingleInstanceGuard.decide(runningPIDs: [], selfPID: 400), .proceed)
    }

    /// Another instance activates the existing app and exits this process, preventing concurrent polling/writes.
    func testOtherInstanceActivatesAndExits() {
        XCTAssertEqual(SingleInstanceGuard.decide(runningPIDs: [400, 501], selfPID: 400),
                       .activateExistingAndExit([501]))
        // If multiple old instances remain, report all, activate the first, and exit this process.
        XCTAssertEqual(SingleInstanceGuard.decide(runningPIDs: [400, 501, 502], selfPID: 400),
                       .activateExistingAndExit([501, 502]))
    }

    /// Production entry checks running bundle IDs and excludes its own PID.
    func testStartupGuardUsesRunningApplicationsExcludingSelf() throws {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        // Only this process matching the bundle identifier permits startup.
        XCTAssertTrue(SingleInstanceGuard.startupGuard(bundleIdentifier: Bundle.main.bundleIdentifier ?? "com.lkangd.winductor",
                                                       selfPID: selfPID,
                                                       runningPIDs: { _ in [selfPID] },
                                                       activate: { _ in XCTFail("Proceed must not activate another process") },
                                                       exitSelf: { _ in XCTFail("Proceed must not exit") }))
        // Another process triggers activation and the injected exit seam without exiting XCTest.
        var activated: [Int32] = []
        var exited = false
        XCTAssertFalse(SingleInstanceGuard.startupGuard(bundleIdentifier: "com.lkangd.winductor",
                                                        selfPID: selfPID,
                                                        runningPIDs: { _ in [selfPID, 999999] },
                                                        activate: { activated.append($0) },
                                                        exitSelf: { _ in exited = true }))
        XCTAssertEqual(activated, [999999])
        XCTAssertTrue(exited)
    }

    // MARK: Restart exits the old process before starting its replacement.

    /// The shell watcher waits for the old PID before open -n.
    func testRestartWatcherWaitsForOldPIDDeathBeforeOpen() {
        let args = SelfRelauncher.restartWatcherArguments(pid: 4242,
                                                          bundlePath: "/Applications/Winductor.app")
        let script = args.joined(separator: " ")
        XCTAssertTrue(script.contains("kill -0 4242"), "Must poll the old process PID")
        XCTAssertTrue(script.contains("open -n"), "Must launch a new instance; without -n, open may activate the old process")
        XCTAssertTrue(script.contains("/Applications/Winductor.app"))
    }

    /// Spawn the independent watcher before cleanly terminating this process.
    func testPerformSpawnsWatcherThenTerminates() throws {
        var order: [String] = []
        SelfRelauncher.perform(
            spawnWatcher: { _, _ in order.append("spawn") },
            terminate: { order.append("terminate") })
        XCTAssertEqual(order, ["spawn", "terminate"], "The watcher must exist before termination")
    }

    /// A thrown spawn error keeps the current instance alive.
    func testPerformKeepsInstanceWhenSpawnFails() {
        var terminated = false
        struct SpawnError: Error {}
        SelfRelauncher.perform(
            spawnWatcher: { _, _ in throw SpawnError() },
            terminate: { terminated = true })
        XCTAssertFalse(terminated, "Keep this instance alive if spawning the watcher fails")
    }
}
