import Darwin
import XCTest
@testable import ClamshellKeeperCore

final class CommandRunnerTests: XCTestCase {
    func testDrainsLargeStdoutAndStderrWithoutDeadlock() throws {
        let script = #"BEGIN { for (i = 0; i < 20000; i++) { print "012345678901234567890123456789"; print "abcdefghijklmnopqrstuvwxyz" > "/dev/stderr" } }"#
        let result = try CommandRunner.runChecked("/usr/bin/awk", [script], timeout: 5)

        XCTAssertGreaterThan(result.stdout.utf8.count, 600_000)
        XCTAssertGreaterThan(result.stderr.utf8.count, 500_000)
    }

    func testTimeoutTerminatesHungCommand() throws {
        let start = Date()
        XCTAssertThrowsError(try CommandRunner.runChecked("/bin/sleep", ["5"], timeout: 0.05)) { error in
            guard case CommandError.timedOut = error else {
                return XCTFail("Expected timeout, got \(error)")
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testDrainsButCapsUnboundedOutput() throws {
        let script = #"BEGIN { for (i = 0; i < 80000; i++) print "012345678901234567890123456789" }"#
        let result = try CommandRunner.runChecked("/usr/bin/awk", [script], timeout: 5)
        XCTAssertLessThan(result.stdout.utf8.count, 1_100_000)
        XCTAssertTrue(result.stdout.contains("[output truncated]"))
    }

    func testCurrentUserProcessQueryShapeIsSupported() throws {
        let result = try CommandRunner.runChecked(
            "/bin/ps",
            ["-U", String(getuid()), "-o", "pid=,command="],
            timeout: 5
        )
        XCTAssertFalse(result.stdout.isEmpty)
        XCTAssertTrue(result.stdout.contains("ClamshellKeeperPackageTests"))
    }
}

final class SleepDisabledParserTests: XCTestCase {
    func testParsesIORegistryAndPMSetForms() {
        XCTAssertEqual(SleepDisabledParser.parse("\"SleepDisabled\" = Yes"), true)
        XCTAssertEqual(SleepDisabledParser.parse(" SleepDisabled 0"), false)
        XCTAssertEqual(SleepDisabledParser.parse(" disablesleep 1"), true)
    }

    func testRejectsUnrelatedOrMalformedValues() {
        XCTAssertNil(SleepDisabledParser.parse("SystemSleepDisabled 1"))
        XCTAssertNil(SleepDisabledParser.parse("SleepDisabled maybe"))
        XCTAssertNil(SleepDisabledParser.parse(""))
    }

    func testRequiresTheExactCombinedNOPASSWDRules() {
        let exact = """
        User test may run the following commands:
            (root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0
        """
        XCTAssertTrue(SudoersRuleVerifier.hasExactManagedPowerRule(in: exact))
        XCTAssertFalse(SudoersRuleVerifier.hasExactManagedPowerRule(in: "(root) NOPASSWD: ALL"))
        XCTAssertFalse(SudoersRuleVerifier.hasExactManagedPowerRule(in: "/usr/bin/pmset -a disablesleep 1"))
        XCTAssertFalse(SudoersRuleVerifier.hasExactManagedPowerRule(
            in: "(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0, /bin/sh"
        ))
    }
}

final class AIProcessDetectorTests: XCTestCase {
    func testRecognizesDirectAndNodeBasedCLIs() {
        XCTAssertTrue(AIProcessDetector.isAICommand("/opt/homebrew/bin/codex"))
        XCTAssertTrue(AIProcessDetector.isAICommand("/usr/local/bin/claude --resume"))
        XCTAssertTrue(AIProcessDetector.isAICommand("node /tmp/node_modules/@openai/codex/bin/codex"))
        XCTAssertTrue(AIProcessDetector.isAICommand("npx /tmp/node_modules/@anthropic-ai/claude-code/index.js"))
    }

    func testRejectsDesktopHelpersAndTextSearches() {
        XCTAssertFalse(AIProcessDetector.isAICommand("/Applications/Codex.app/Contents/Resources/codex app-server"))
        XCTAssertFalse(AIProcessDetector.isAICommand("rg @openai/codex Sources"))
        XCTAssertFalse(AIProcessDetector.isAICommand("vim notes-about-claude-code.md"))
        XCTAssertFalse(AIProcessDetector.isAICommand("/tmp/ClamshellKeeper codex"))
    }

    func testParsesProcessTable() {
        let output = """
          12 /opt/homebrew/bin/codex
          13 /usr/bin/rg claude-code
        invalid
        """
        XCTAssertEqual(AIProcessDetector.processes(in: output), [
            AIProcess(pid: 12, command: "/opt/homebrew/bin/codex")
        ])
    }
}

final class SessionTimerTests: XCTestCase {
    func testCreatesAndPreservesAbsoluteDeadline() {
        let now = Date(timeIntervalSince1970: 1_000)
        let deadline = SessionTimer.deadline(for: .threeHours, now: now)
        XCTAssertEqual(deadline, Date(timeIntervalSince1970: 11_800))
        XCTAssertEqual(SessionTimer.remaining(until: deadline!, now: now.addingTimeInterval(600)), 10_200)
    }

    func testUntilOffHasNoDeadlineAndExpiredTimeClampsToZero() {
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertNil(SessionTimer.deadline(for: .untilOff, now: now))
        XCTAssertEqual(SessionTimer.remaining(until: now.addingTimeInterval(-1), now: now), 0)
    }
}

final class ManagedSessionStoreTests: XCTestCase {
    private var temporaryDirectory: URL!
    private var store: ManagedSessionStore!

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClamshellKeeperTests-\(UUID().uuidString)", isDirectory: true)
        store = ManagedSessionStore(leaseURL: temporaryDirectory.appendingPathComponent("session.json"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temporaryDirectory)
    }

    func testCreateUpdateResolveAndRemove() throws {
        var lease = makeLease()
        try store.create(lease)
        XCTAssertEqual(try store.load(), lease)

        lease.transition(to: .activating, atUptime: 110)
        try store.update(lease)
        lease.transition(to: .active, atUptime: 115)
        lease.heartbeatUptime = 120
        try store.update(lease)
        XCTAssertEqual(try store.load(), lease)

        var actionCalled = false
        let matched = try store.resolveIfCurrent(id: lease.id, ownerPID: lease.ownerPID) { current in
            actionCalled = true
            XCTAssertEqual(current, lease)
            return true
        }
        XCTAssertTrue(matched)
        XCTAssertTrue(actionCalled)
        XCTAssertNil(try store.load())
    }

    func testRejectsCompetingLeaseAndStaleResolver() throws {
        let lease = makeLease()
        try store.create(lease)
        XCTAssertThrowsError(try store.create(makeLease()))

        var actionCalled = false
        let matched = try store.resolveIfCurrent(id: UUID(), ownerPID: lease.ownerPID) { _ in
            actionCalled = true
            return true
        }
        XCTAssertFalse(matched)
        XCTAssertFalse(actionCalled)
        XCTAssertEqual(try store.load(), lease)
    }

    func testUsesPrivateFileAndDirectoryPermissions() throws {
        let lease = makeLease()
        try store.create(lease)
        let fileAttributes = try FileManager.default.attributesOfItem(atPath: store.leaseURL.path)
        let directoryAttributes = try FileManager.default.attributesOfItem(atPath: temporaryDirectory.path)
        XCTAssertEqual(fileAttributes[.posixPermissions] as? NSNumber, NSNumber(value: 0o600))
        XCTAssertEqual(directoryAttributes[.posixPermissions] as? NSNumber, NSNumber(value: 0o700))
    }

    func testLegacyLeaseDecodesWithSafeDefaults() throws {
        let id = UUID()
        let data = Data(
            """
            {
              "schemaVersion": 1,
              "id": "\(id.uuidString)",
              "ownerPID": 42,
              "bootSessionID": "boot",
              "phase": "arming",
              "createdAt": 100,
              "createdAtUptime": 100,
              "deadline": 200,
              "deadlineUptime": 200,
              "heartbeatUptime": 100
            }
            """.utf8
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970

        let lease = try decoder.decode(ManagedSessionLease.self, from: data)

        XCTAssertNil(lease.ownerProcessStartToken)
        XCTAssertNil(lease.baselineWasConfirmedOff)
        XCTAssertNil(lease.activationProcessGroupID)
        XCTAssertNil(lease.activationProcessStartToken)
        XCTAssertEqual(lease.phaseChangedAtUptime, lease.createdAtUptime)
    }

    func testTransitionRecordsPhaseChangeUptime() {
        var lease = makeLease()

        lease.transition(to: .active, atUptime: 125)

        XCTAssertEqual(lease.phase, .active)
        XCTAssertEqual(lease.phaseChangedAtUptime, 125)
    }

    func testTwoPhaseRemovalAllowsMutableMetadataUpdates() throws {
        var lease = makeLease(
            ownerProcessStartToken: "process-start-a",
            baselineWasConfirmedOff: true
        )
        try store.create(lease)
        let snapshot = try XCTUnwrap(store.snapshotIfCurrent(
            id: lease.id,
            ownerPID: lease.ownerPID,
            ownerProcessStartToken: "process-start-a"
        ))

        lease.transition(to: .activating, atUptime: 105)
        try store.update(lease)
        lease.transition(to: .active, atUptime: 110)
        lease.heartbeatUptime = 120
        try store.update(lease)

        XCTAssertTrue(try store.removeIfCurrent(snapshot))
        XCTAssertNil(try store.load())
    }

    func testUpdateRejectsChangedOwnerIdentity() throws {
        let lease = makeLease(ownerProcessStartToken: "process-start-a")
        try store.create(lease)

        var changed = lease
        changed.ownerProcessStartToken = "process-start-b"
        XCTAssertThrowsError(try store.update(changed))

        XCTAssertEqual(try store.load(), lease)
        XCTAssertNotNil(try store.snapshotIfCurrent(
            id: lease.id,
            ownerPID: lease.ownerPID,
            ownerProcessStartToken: "process-start-a"
        ))
    }

    func testStaleWriterCannotEraseProcessGroupOrReleasedTombstone() throws {
        let staleArming = makeLease(ownerProcessStartToken: "process-start-a")
        try store.create(staleArming)

        var activating = staleArming
        activating = try store.mutateIfCurrent(matching: activating) { lease in
            lease.transition(to: .activating, atUptime: 105)
        }
        activating = try store.mutateIfCurrent(
            matching: activating,
            allowActivationProcessGroupChange: true
        ) { lease in
            lease.activationProcessGroupID = 777
            lease.activationProcessStartToken = "power-start"
        }

        var staleRelease = staleArming
        staleRelease.transition(to: .releasing, atUptime: 110)
        XCTAssertThrowsError(try store.update(staleRelease))
        XCTAssertEqual(try store.load()?.activationProcessGroupID, 777)

        let released = try store.mutateIfCurrent(matching: activating) { lease in
            lease.transition(to: .released, atUptime: 115)
        }
        XCTAssertEqual(released.phase, .released)

        var staleHeartbeat = activating
        staleHeartbeat.heartbeatUptime = 999
        XCTAssertThrowsError(try store.update(staleHeartbeat))
        XCTAssertEqual(try store.load()?.phase, .released)
        XCTAssertEqual(try store.load()?.activationProcessGroupID, 777)
    }

    private func makeLease(
        ownerProcessStartToken: String? = nil,
        baselineWasConfirmedOff: Bool? = nil
    ) -> ManagedSessionLease {
        ManagedSessionLease(
            ownerPID: 42,
            ownerProcessStartToken: ownerProcessStartToken,
            bootSessionID: "boot",
            phase: .arming,
            createdAt: Date(timeIntervalSince1970: 100),
            createdAtUptime: 100,
            baselineWasConfirmedOff: baselineWasConfirmedOff,
            deadline: Date(timeIntervalSince1970: 200),
            deadlineUptime: 200,
            heartbeatUptime: 100
        )
    }
}

final class WatchdogPolicyTests: XCTestCase {
    func testParentExitAndDeadlineTakePriority() {
        let lease = makeLease()
        XCTAssertEqual(
            WatchdogPolicy.trigger(
                lease: lease,
                currentBootSessionID: "boot",
                nowUptime: 101,
                now: Date(timeIntervalSince1970: 101),
                parentIsAlive: false
            ),
            .parentExited
        )
        XCTAssertEqual(
            WatchdogPolicy.trigger(
                lease: lease,
                currentBootSessionID: "boot",
                nowUptime: 200,
                now: Date(timeIntervalSince1970: 200),
                parentIsAlive: true
            ),
            .deadlineReached
        )
    }

    func testHeartbeatAndReleasingTimeouts() {
        var lease = makeLease()
        lease.deadlineUptime = nil
        XCTAssertEqual(
            WatchdogPolicy.trigger(
                lease: lease,
                currentBootSessionID: "boot",
                nowUptime: 401,
                now: Date(timeIntervalSince1970: 101),
                parentIsAlive: true
            ),
            .heartbeatExpired
        )

        lease.phase = .releasing
        XCTAssertEqual(
            WatchdogPolicy.trigger(
                lease: lease,
                currentBootSessionID: "boot",
                nowUptime: 116,
                now: Date(timeIntervalSince1970: 101),
                parentIsAlive: true
            ),
            .releasingStalled
        )
    }

    func testActivationTimeoutCoversArmingAndActivatingUsingPhaseChange() {
        var lease = makeLease()
        lease.deadline = nil
        lease.deadlineUptime = nil
        lease.transition(to: .arming, atUptime: 100)
        lease.heartbeatUptime = 115

        XCTAssertEqual(
            WatchdogPolicy.trigger(
                lease: lease,
                currentBootSessionID: "boot",
                nowUptime: 116,
                now: Date(timeIntervalSince1970: 116),
                parentIsAlive: true
            ),
            .armingStalled
        )

        lease.transition(to: .activating, atUptime: 200)
        lease.heartbeatUptime = 215
        XCTAssertEqual(
            WatchdogPolicy.trigger(
                lease: lease,
                currentBootSessionID: "boot",
                nowUptime: 216,
                now: Date(timeIntervalSince1970: 216),
                parentIsAlive: true
            ),
            .armingStalled
        )
    }

    func testReleasedTombstoneNeverTriggersRecovery() {
        var lease = makeLease()
        lease.transition(to: .released, atUptime: 110)

        XCTAssertNil(
            WatchdogPolicy.trigger(
                lease: lease,
                currentBootSessionID: "different-boot",
                nowUptime: 1_000,
                now: Date(timeIntervalSince1970: 1_000),
                parentIsAlive: false
            )
        )
    }

    func testWallClockDeadlineCatchesSleepTime() {
        var lease = makeLease()
        lease.deadlineUptime = 1_000
        XCTAssertEqual(
            WatchdogPolicy.trigger(
                lease: lease,
                currentBootSessionID: "boot",
                nowUptime: 150,
                now: Date(timeIntervalSince1970: 200),
                parentIsAlive: true
            ),
            .deadlineReached
        )
    }

    func testHealthyLeaseDoesNothing() {
        XCTAssertNil(
            WatchdogPolicy.trigger(
                lease: makeLease(),
                currentBootSessionID: "boot",
                nowUptime: 110,
                now: Date(timeIntervalSince1970: 110),
                parentIsAlive: true
            )
        )
    }

    private func makeLease() -> ManagedSessionLease {
        ManagedSessionLease(
            ownerPID: 42,
            bootSessionID: "boot",
            phase: .active,
            createdAt: Date(timeIntervalSince1970: 100),
            createdAtUptime: 100,
            deadline: Date(timeIntervalSince1970: 200),
            deadlineUptime: 200,
            heartbeatUptime: 100
        )
    }
}

final class WatchdogIntegrationTests: XCTestCase {
    func testWatchdogBecomesReadyAndCancelCleansUnactivatedLease() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let executable = root.appendingPathComponent(".build/debug/ClamshellKeeperWatchdog")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: executable.path))

        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClamshellKeeperWatchdogTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let store = ManagedSessionStore(leaseURL: temporaryDirectory.appendingPathComponent("session.json"))
        let uptime = ProcessInfo.processInfo.systemUptime
        let lease = ManagedSessionLease(
            ownerPID: getpid(),
            ownerProcessStartToken: ProcessIdentity.startToken(pid: getpid()),
            bootSessionID: SystemBootIdentifier.current(),
            phase: .arming,
            createdAt: Date(),
            createdAtUptime: uptime,
            phaseChangedAtUptime: uptime,
            baselineWasConfirmedOff: true,
            deadline: nil,
            deadlineUptime: nil,
            heartbeatUptime: uptime
        )
        try store.create(lease)

        let input = Pipe()
        let output = Pipe()
        let process = Process()
        process.executableURL = executable
        process.arguments = [store.leaseURL.path, lease.id.uuidString, String(lease.ownerPID)]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let inputFlags = Darwin.fcntl(input.fileHandleForWriting.fileDescriptor, F_GETFD)
        _ = Darwin.fcntl(
            input.fileHandleForWriting.fileDescriptor,
            F_SETFD,
            inputFlags | FD_CLOEXEC
        )
        let exited = expectation(description: "watchdog exited after cancel")
        process.terminationHandler = { _ in exited.fulfill() }
        try process.run()
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()

        var readiness = pollfd(
            fd: output.fileHandleForReading.fileDescriptor,
            events: Int16(POLLIN | POLLHUP),
            revents: 0
        )
        XCTAssertGreaterThan(Darwin.poll(&readiness, 1, 2_000), 0)
        let readyData = try output.fileHandleForReading.read(upToCount: 46)
        XCTAssertEqual(
            readyData.map { String(decoding: $0, as: UTF8.self) },
            "READY v1 \(lease.id.uuidString)\n"
        )

        try input.fileHandleForWriting.write(
            contentsOf: Data("CANCEL v1 \(lease.id.uuidString)\n".utf8)
        )
        try input.fileHandleForWriting.close()
        wait(for: [exited], timeout: 2)
        if process.isRunning { process.terminate() }

        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertNil(try store.load())
    }

    func testParentEOFPrioritizesCleanupBeforeActivation() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let executable = root.appendingPathComponent(".build/debug/ClamshellKeeperWatchdog")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: executable.path))

        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClamshellKeeperWatchdogEOFTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let store = ManagedSessionStore(leaseURL: temporaryDirectory.appendingPathComponent("session.json"))
        let uptime = ProcessInfo.processInfo.systemUptime
        let lease = ManagedSessionLease(
            ownerPID: getpid(),
            ownerProcessStartToken: ProcessIdentity.startToken(pid: getpid()),
            bootSessionID: SystemBootIdentifier.current(),
            phase: .arming,
            createdAt: Date(),
            createdAtUptime: uptime,
            phaseChangedAtUptime: uptime,
            baselineWasConfirmedOff: true,
            deadline: nil,
            deadlineUptime: nil,
            heartbeatUptime: uptime
        )
        try store.create(lease)

        let input = Pipe()
        let output = Pipe()
        let process = Process()
        process.executableURL = executable
        process.arguments = [store.leaseURL.path, lease.id.uuidString, String(lease.ownerPID)]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let inputFlags = Darwin.fcntl(input.fileHandleForWriting.fileDescriptor, F_GETFD)
        _ = Darwin.fcntl(
            input.fileHandleForWriting.fileDescriptor,
            F_SETFD,
            inputFlags | FD_CLOEXEC
        )
        let exited = expectation(description: "watchdog exited after parent EOF")
        process.terminationHandler = { _ in exited.fulfill() }
        try process.run()
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()

        _ = try output.fileHandleForReading.read(upToCount: 46)
        try input.fileHandleForWriting.close()
        wait(for: [exited], timeout: 2)
        if process.isRunning { process.terminate() }

        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertNil(try store.load())
    }
}

final class ProcessIdentityTests: XCTestCase {
    func testStartTokenPreventsPIDReuseImpersonation() throws {
        let token = try XCTUnwrap(ProcessIdentity.startToken(pid: getpid()))
        XCTAssertTrue(ProcessIdentity.isAlive(pid: getpid(), expectedStartToken: token))
        XCTAssertFalse(ProcessIdentity.isAlive(pid: getpid(), expectedStartToken: "not-the-start-token"))
    }
}

final class ProcessGroupCommandRunnerTests: XCTestCase {
    func testRecoveryKillsDelayedProcessGroupBeforeSideEffect() throws {
        let marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClamshellKeeper-delayed-on-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }

        let result = try ProcessGroupCommandRunner.run(
            "/bin/sh",
            ["-c", "sleep 1; /usr/bin/touch \(marker.path)"],
            timeout: 3
        ) { processGroupID, startToken in
            DispatchQueue.global(qos: .userInitiated).async {
                Thread.sleep(forTimeInterval: 0.1)
                _ = ProcessGroupCommandRunner.terminateAndWait(
                    processGroupID: processGroupID,
                    expectedStartToken: startToken
                )
            }
        }

        XCTAssertFalse(result.succeeded)
        Thread.sleep(forTimeInterval: 1.1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testTimeoutKillsAndReapsWholeProcessGroup() {
        let start = Date()
        XCTAssertThrowsError(
            try ProcessGroupCommandRunner.run(
                "/bin/sh",
                ["-c", "sleep 5 & wait"],
                timeout: 0.05,
                didSpawnSuspended: { _, _ in }
            )
        ) { error in
            guard case ProcessGroupCommandError.timedOut = error else {
                return XCTFail("Expected process-group timeout, got \(error)")
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }
}

final class LineFrameDecoderTests: XCTestCase {
    func testDecodesSplitAndCoalescedFrames() throws {
        var decoder = LineFrameDecoder()
        XCTAssertEqual(try decoder.append(Data("ACT".utf8)), [])
        XCTAssertEqual(
            try decoder.append(Data("IVATE v1 id\nHEARTBEAT v1 1\nPART".utf8)),
            ["ACTIVATE v1 id", "HEARTBEAT v1 1"]
        )
        XCTAssertEqual(try decoder.append(Data("IAL\n".utf8)), ["PARTIAL"])
    }

    func testRejectsEmptyInvalidAndOversizedFrames() throws {
        var empty = LineFrameDecoder()
        XCTAssertThrowsError(try empty.append(Data("\n".utf8))) { error in
            XCTAssertEqual(error as? LineFrameError, .emptyFrame)
        }

        var invalid = LineFrameDecoder()
        XCTAssertThrowsError(try invalid.append(Data([0xFF, 0x0A]))) { error in
            XCTAssertEqual(error as? LineFrameError, .invalidUTF8)
        }

        var oversized = LineFrameDecoder(maximumBufferedBytes: 4)
        XCTAssertThrowsError(try oversized.append(Data("12345".utf8))) { error in
            XCTAssertEqual(error as? LineFrameError, .oversized)
        }
    }
}
