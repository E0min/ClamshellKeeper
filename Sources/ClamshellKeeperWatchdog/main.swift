import ClamshellKeeperCore
import Darwin
import Foundation

private enum Constants {
    static let sudo = "/usr/bin/sudo"
    static let pmset = "/usr/bin/pmset"
    static let ioreg = "/usr/sbin/ioreg"
    static let pollIntervalMilliseconds: Int32 = 1_000
}

private struct WatchdogArguments {
    let leaseURL: URL
    let leaseID: UUID
    let ownerPID: Int32

    init?(_ arguments: [String]) {
        guard
            arguments.count == 3,
            let id = UUID(uuidString: arguments[1]),
            let pid = Int32(arguments[2])
        else {
            return nil
        }

        leaseURL = URL(fileURLWithPath: arguments[0])
        leaseID = id
        ownerPID = pid
    }
}

private func closeOnExec(_ descriptor: Int32) {
    let flags = Darwin.fcntl(descriptor, F_GETFD)
    if flags >= 0 {
        _ = Darwin.fcntl(descriptor, F_SETFD, flags | FD_CLOEXEC)
    }
}

private func writeFrame(_ frame: String) -> Bool {
    var data = Data("\(frame)\n".utf8)
    return data.withUnsafeMutableBytes { rawBuffer in
        guard var base = rawBuffer.baseAddress else { return false }
        var remaining = rawBuffer.count
        while remaining > 0 {
            let count = Darwin.write(STDOUT_FILENO, base, remaining)
            if count < 0 {
                if errno == EINTR { continue }
                return false
            }
            remaining -= count
            base = base.advanced(by: count)
        }
        return true
    }
}

private func remainingTime(until deadlineUptime: TimeInterval, cappedAt cap: TimeInterval) -> TimeInterval? {
    let remaining = deadlineUptime - ProcessInfo.processInfo.systemUptime
    guard remaining > 0 else { return nil }
    return min(remaining, cap)
}

private func readSleepDisabled(deadlineUptime: TimeInterval) -> PowerState {
    guard let ioregTimeout = remainingTime(until: deadlineUptime, cappedAt: 1) else {
        return .unknown
    }
    if let output = try? CommandRunner.runChecked(
        Constants.ioreg,
        ["-r", "-k", "SleepDisabled", "-d", "1"],
        timeout: ioregTimeout
    ).stdout, let value = SleepDisabledParser.parse(output) {
        return value ? .on : .off
    }

    guard let pmsetTimeout = remainingTime(until: deadlineUptime, cappedAt: 1) else {
        return .unknown
    }
    if let output = try? CommandRunner.runChecked(
        Constants.pmset,
        ["-g"],
        timeout: pmsetTimeout
    ).stdout, let value = SleepDisabledParser.parse(output) {
        return value ? .on : .off
    }

    return .unknown
}

private func runPowerCommand(
    _ enabled: Bool,
    deadlineUptime: TimeInterval,
    didSpawnSuspended: (Int32, String) throws -> Void = { _, _ in }
) -> Bool {
    guard let timeout = remainingTime(until: deadlineUptime, cappedAt: 5) else {
        return false
    }
    do {
        let result = try ProcessGroupCommandRunner.run(
            Constants.sudo,
            ["-n", Constants.pmset, "-a", "disablesleep", enabled ? "1" : "0"],
            timeout: timeout,
            didSpawnSuspended: didSpawnSuspended
        )
        return result.succeeded
    } catch {
        return false
    }
}

private func waitForSleepDisabled(_ enabled: Bool, deadlineUptime: TimeInterval) -> Bool {
    while ProcessInfo.processInfo.systemUptime < deadlineUptime {
        if readSleepDisabled(deadlineUptime: deadlineUptime) == (enabled ? .on : .off) {
            return true
        }
        let remaining = deadlineUptime - ProcessInfo.processInfo.systemUptime
        if remaining > 0 {
            Thread.sleep(forTimeInterval: min(0.1, remaining))
        }
    }
    return false
}

/// Off is deliberately idempotent. Two separated reads prevent a settling
/// transition from being mistaken for a stable recovery.
private func turnOffAndVerifyStable() -> Bool {
    let deadline = ProcessInfo.processInfo.systemUptime + 8
    let commandSucceeded = runPowerCommand(false, deadlineUptime: deadline)
    if !commandSucceeded, readSleepDisabled(deadlineUptime: deadline) != .off {
        return false
    }

    guard waitForSleepDisabled(false, deadlineUptime: deadline) else { return false }
    Thread.sleep(forTimeInterval: 0.25)
    return readSleepDisabled(deadlineUptime: deadline) == .off
}

private func cleanupWithoutChangingPower(
    store: ManagedSessionStore,
    initialLease: ManagedSessionLease
) -> Never {
    do {
        if let lease = try store.load(), lease.id == initialLease.id {
            let released = try store.mutateIfCurrent(matching: lease) { current in
                guard current.activationProcessGroupID == nil else {
                    throw LeaseStoreError.leaseChanged
                }
                current.transition(to: .released, atUptime: ProcessInfo.processInfo.systemUptime)
            }
            try store.remove(matching: released.id)
        }
    } catch {
        // The parent also retries tombstone cleanup. This watchdog must not
        // mutate an external power setting when it never attempted activation.
    }
    exit(EXIT_SUCCESS)
}

private func terminateRecordedActivationIfNeeded(
    _ lease: ManagedSessionLease,
    store: ManagedSessionStore
) -> Bool {
    guard
        lease.bootSessionID == SystemBootIdentifier.current(),
        let processGroupID = lease.activationProcessGroupID
    else {
        return true
    }

    guard ProcessGroupCommandRunner.terminateAndWait(
        processGroupID: processGroupID,
        expectedStartToken: lease.activationProcessStartToken
    ) else {
        return false
    }

    do {
        _ = try store.mutateIfCurrent(
            matching: lease,
            allowActivationProcessGroupChange: true
        ) { current in
            current.activationProcessGroupID = nil
            current.activationProcessStartToken = nil
        }
        return true
    } catch {
        // The next recovery attempt repeats identity-checked termination.
        return false
    }
}

private func emergencyOff(
    store: ManagedSessionStore,
    initialLease: ManagedSessionLease
) -> Never {
    let retryDelays: [TimeInterval] = [1, 5, 30, 60, 5 * 60]
    var attempt = 0

    while true {
        var leaseStillExists = false
        var observedLease: ManagedSessionLease?
        do {
            if let current = try store.load() {
                guard
                    current.id == initialLease.id,
                    current.ownerPID == initialLease.ownerPID,
                    current.ownerProcessStartToken == initialLease.ownerProcessStartToken,
                    current.createdAtUptime == initialLease.createdAtUptime
                else {
                    exit(EXIT_SUCCESS)
                }
                if current.phase == .released {
                    exit(EXIT_SUCCESS)
                }
                leaseStillExists = true
                observedLease = current
            }
        } catch {
            // This process validated the lease before announcing READY. A
            // later read/decode failure cannot silently retire its guardian.
        }

        if let observedLease, !terminateRecordedActivationIfNeeded(observedLease, store: store) {
            let delay = retryDelays[min(attempt, retryDelays.count - 1)]
            attempt += 1
            Thread.sleep(forTimeInterval: delay)
            continue
        }

        // Revalidate immediately before every Off attempt. A released
        // tombstone always wins over a pending guardian retry.
        do {
            if let current = try store.load() {
                guard
                    current.id == initialLease.id,
                    current.ownerPID == initialLease.ownerPID,
                    current.ownerProcessStartToken == initialLease.ownerProcessStartToken,
                    current.createdAtUptime == initialLease.createdAtUptime
                else {
                    exit(EXIT_SUCCESS)
                }
                if current.phase == .released {
                    exit(EXIT_SUCCESS)
                }
                leaseStillExists = true
            }
        } catch {
            // The already validated guardian fails safe to Off.
        }

        if turnOffAndVerifyStable() {
            if !leaseStillExists {
                exit(EXIT_SUCCESS)
            }
            do {
                guard let current = try store.load() else {
                    exit(EXIT_SUCCESS)
                }
                guard
                    current.id == initialLease.id,
                    current.ownerPID == initialLease.ownerPID,
                    current.ownerProcessStartToken == initialLease.ownerProcessStartToken,
                    current.createdAtUptime == initialLease.createdAtUptime
                else {
                    exit(EXIT_SUCCESS)
                }

                let released = try store.mutateIfCurrent(matching: current) { lease in
                    lease.transition(to: .released, atUptime: ProcessInfo.processInfo.systemUptime)
                    lease.heartbeatUptime = ProcessInfo.processInfo.systemUptime
                }
                try store.remove(matching: released.id)
                exit(EXIT_SUCCESS)
            } catch {
                // Keep the verified-Off tombstone and retry cleanup. Never
                // accept a changed lease identity.
            }
        }

        let delay = retryDelays[min(attempt, retryDelays.count - 1)]
        attempt += 1
        Thread.sleep(forTimeInterval: delay)
    }
}

guard let arguments = WatchdogArguments(Array(CommandLine.arguments.dropFirst())) else {
    exit(EXIT_FAILURE)
}

// A closed reply pipe is a recovery signal, not a reason for SIGPIPE to kill
// the guardian between a successful On and its emergency Off.
_ = Darwin.signal(SIGPIPE, SIG_IGN)
closeOnExec(STDIN_FILENO)
closeOnExec(STDOUT_FILENO)

let store = ManagedSessionStore(leaseURL: arguments.leaseURL)
let bootSessionID = SystemBootIdentifier.current()
guard
    let initialLease = try? store.load(),
    initialLease.id == arguments.leaseID,
    initialLease.ownerPID == arguments.ownerPID,
    initialLease.phase != .released
else {
    exit(EXIT_FAILURE)
}

// A legacy arming lease has no confirmed baseline marker and may come from an
// older build that launched On outside the guardian, so recover it as unsafe.
var mayHaveEnabled = initialLease.phase != .arming || initialLease.baselineWasConfirmedOff != true
guard writeFrame("READY v1 \(arguments.leaseID.uuidString)") else {
    if mayHaveEnabled {
        emergencyOff(store: store, initialLease: initialLease)
    }
    cleanupWithoutChangingPower(store: store, initialLease: initialLease)
}

var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN | POLLHUP), revents: 0)
var protocolDecoder = LineFrameDecoder()

while true {
    let pollResult = Darwin.poll(&input, 1, Constants.pollIntervalMilliseconds)
    if pollResult > 0 {
        // If a command and parent death arrive together, parent death wins.
        // In particular, an unread ACTIVATE can never start after EOF.
        if input.revents & Int16(POLLHUP) != 0 {
            if mayHaveEnabled {
                emergencyOff(store: store, initialLease: initialLease)
            }
            cleanupWithoutChangingPower(store: store, initialLease: initialLease)
        }

        if input.revents & Int16(POLLIN) != 0 {
            var bytes = [UInt8](repeating: 0, count: 512)
            let count = Darwin.read(STDIN_FILENO, &bytes, bytes.count)
            if count <= 0 {
                if mayHaveEnabled {
                    emergencyOff(store: store, initialLease: initialLease)
                }
                cleanupWithoutChangingPower(store: store, initialLease: initialLease)
            }

            let frames: [String]
            do {
                frames = try protocolDecoder.append(Data(bytes.prefix(Int(count))))
            } catch {
                if mayHaveEnabled {
                    emergencyOff(store: store, initialLease: initialLease)
                }
                cleanupWithoutChangingPower(store: store, initialLease: initialLease)
            }

            for frame in frames {
                if frame == "ACTIVATE v1 \(arguments.leaseID.uuidString)" {
                    guard !mayHaveEnabled else {
                        emergencyOff(store: store, initialLease: initialLease)
                    }

                    do {
                        let activationDeadline = ProcessInfo.processInfo.systemUptime + 10
                        guard var lease = try store.load(), lease.id == initialLease.id else {
                            exit(EXIT_SUCCESS)
                        }
                        guard lease.phase == .arming, lease.baselineWasConfirmedOff == true else {
                            _ = writeFrame("ERROR v1 \(arguments.leaseID.uuidString)")
                            continue
                        }
                        guard readSleepDisabled(deadlineUptime: activationDeadline) == .off else {
                            _ = writeFrame("EXTERNAL v1 \(arguments.leaseID.uuidString)")
                            continue
                        }

                        lease = try store.mutateIfCurrent(matching: lease) { current in
                            current.transition(to: .activating, atUptime: ProcessInfo.processInfo.systemUptime)
                            current.heartbeatUptime = ProcessInfo.processInfo.systemUptime
                        }
                        mayHaveEnabled = true

                        let commandSucceeded = runPowerCommand(
                            true,
                            deadlineUptime: activationDeadline
                        ) { processGroupID, processStartToken in
                            guard
                                let journal = try store.load(),
                                journal.id == initialLease.id,
                                journal.phase == .activating
                            else {
                                throw LeaseStoreError.leaseChanged
                            }
                            _ = try store.mutateIfCurrent(
                                matching: journal,
                                allowActivationProcessGroupChange: true
                            ) { current in
                                current.activationProcessGroupID = processGroupID
                                current.activationProcessStartToken = processStartToken
                                current.heartbeatUptime = ProcessInfo.processInfo.systemUptime
                            }
                        }

                        guard let postCommandLease = try store.load(), postCommandLease.id == initialLease.id else {
                            emergencyOff(store: store, initialLease: initialLease)
                        }
                        _ = try store.mutateIfCurrent(
                            matching: postCommandLease,
                            allowActivationProcessGroupChange: true
                        ) { current in
                            current.activationProcessGroupID = nil
                            current.activationProcessStartToken = nil
                            current.heartbeatUptime = ProcessInfo.processInfo.systemUptime
                        }

                        guard
                            commandSucceeded,
                            waitForSleepDisabled(true, deadlineUptime: activationDeadline)
                        else {
                            _ = writeFrame("ERROR v1 \(arguments.leaseID.uuidString)")
                            continue
                        }

                        guard let activeLease = try store.load(), activeLease.id == initialLease.id else {
                            emergencyOff(store: store, initialLease: initialLease)
                        }
                        _ = try store.mutateIfCurrent(matching: activeLease) { current in
                            current.transition(to: .active, atUptime: ProcessInfo.processInfo.systemUptime)
                            current.heartbeatUptime = ProcessInfo.processInfo.systemUptime
                        }

                        guard writeFrame("ACTIVE v1 \(arguments.leaseID.uuidString)") else {
                            emergencyOff(store: store, initialLease: initialLease)
                        }
                    } catch {
                        emergencyOff(store: store, initialLease: initialLease)
                    }
                } else if frame == "CANCEL v1 \(arguments.leaseID.uuidString)" {
                    if mayHaveEnabled {
                        emergencyOff(store: store, initialLease: initialLease)
                    }
                    cleanupWithoutChangingPower(store: store, initialLease: initialLease)
                } else {
                    if mayHaveEnabled {
                        emergencyOff(store: store, initialLease: initialLease)
                    }
                    cleanupWithoutChangingPower(store: store, initialLease: initialLease)
                }
            }
        }
    } else if pollResult < 0, errno != EINTR {
        if mayHaveEnabled {
            emergencyOff(store: store, initialLease: initialLease)
        }
        cleanupWithoutChangingPower(store: store, initialLease: initialLease)
    }

    let lease: ManagedSessionLease
    do {
        guard let current = try store.load() else {
            if mayHaveEnabled {
                emergencyOff(store: store, initialLease: initialLease)
            }
            cleanupWithoutChangingPower(store: store, initialLease: initialLease)
        }
        guard
            current.id == initialLease.id,
            current.ownerPID == initialLease.ownerPID,
            current.ownerProcessStartToken == initialLease.ownerProcessStartToken,
            current.createdAtUptime == initialLease.createdAtUptime
        else {
            exit(EXIT_SUCCESS)
        }
        if current.phase == .released {
            exit(EXIT_SUCCESS)
        }
        lease = current
    } catch {
        if mayHaveEnabled {
            emergencyOff(store: store, initialLease: initialLease)
        }
        cleanupWithoutChangingPower(store: store, initialLease: initialLease)
    }

    if WatchdogPolicy.trigger(
        lease: lease,
        currentBootSessionID: bootSessionID,
        nowUptime: ProcessInfo.processInfo.systemUptime,
        now: Date(),
        parentIsAlive: ProcessIdentity.isAlive(
            pid: arguments.ownerPID,
            expectedStartToken: lease.ownerProcessStartToken
        )
    ) != nil {
        if mayHaveEnabled || lease.phase != .arming {
            emergencyOff(store: store, initialLease: initialLease)
        }
        cleanupWithoutChangingPower(store: store, initialLease: initialLease)
    }
}
