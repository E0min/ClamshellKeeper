import Darwin
import Foundation

public struct ProcessGroupCommandResult: Sendable {
    public let processGroupID: Int32
    public let terminationStatus: Int32

    public var succeeded: Bool { terminationStatus == 0 }
}

public enum ProcessGroupCommandError: LocalizedError, Sendable {
    case spawn(Int32)
    case identityUnavailable
    case journal(ErrorDescription)
    case resume(Int32)
    case wait(Int32)
    case timedOut

    public struct ErrorDescription: Error, Sendable {
        public let message: String

        public init(_ error: Error) {
            message = error.localizedDescription
        }
    }

    public var errorDescription: String? {
        switch self {
        case .spawn(let code):
            return "Could not start the managed power command: \(String(cString: strerror(code)))."
        case .identityUnavailable:
            return "Could not record the managed power command identity."
        case .journal(let description):
            return "Could not journal the managed power command: \(description.message)"
        case .resume(let code):
            return "Could not resume the managed power command: \(String(cString: strerror(code)))."
        case .wait(let code):
            return "Could not wait for the managed power command: \(String(cString: strerror(code)))."
        case .timedOut:
            return "The managed power command timed out."
        }
    }
}

/// Launches a command in its own process group, initially suspended. The
/// caller must durably journal the group identity in `didSpawnSuspended`
/// before this runner sends SIGCONT.
public enum ProcessGroupCommandRunner {
    public static func run(
        _ executable: String,
        _ arguments: [String],
        timeout: TimeInterval,
        didSpawnSuspended: (Int32, String) throws -> Void
    ) throws -> ProcessGroupCommandResult {
        var fileActions: posix_spawn_file_actions_t? = nil
        var attributes: posix_spawnattr_t? = nil
        guard posix_spawn_file_actions_init(&fileActions) == 0 else {
            throw ProcessGroupCommandError.spawn(errno)
        }
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        guard posix_spawnattr_init(&attributes) == 0 else {
            throw ProcessGroupCommandError.spawn(errno)
        }
        defer { posix_spawnattr_destroy(&attributes) }

        _ = posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        _ = posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        _ = posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)

        let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_START_SUSPENDED)
        guard posix_spawnattr_setflags(&attributes, flags) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0 else {
            throw ProcessGroupCommandError.spawn(errno)
        }

        let command = [executable] + arguments
        let duplicated = command.map { strdup($0) }
        defer { duplicated.forEach { free($0) } }
        var argv = duplicated + [nil]
        var pid: pid_t = 0
        let spawnCode = executable.withCString { executablePointer in
            posix_spawn(
                &pid,
                executablePointer,
                &fileActions,
                &attributes,
                &argv,
                environ
            )
        }
        guard spawnCode == 0 else {
            throw ProcessGroupCommandError.spawn(spawnCode)
        }

        guard let startToken = ProcessIdentity.startToken(pid: pid) else {
            terminateChildGroupAndReap(pid)
            throw ProcessGroupCommandError.identityUnavailable
        }

        do {
            try didSpawnSuspended(pid, startToken)
        } catch {
            terminateChildGroupAndReap(pid)
            throw ProcessGroupCommandError.journal(.init(error))
        }

        guard Darwin.kill(-pid, SIGCONT) == 0 else {
            let code = errno
            terminateChildGroupAndReap(pid)
            throw ProcessGroupCommandError.resume(code)
        }

        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var status: Int32 = 0
        while true {
            let waited = Darwin.waitpid(pid, &status, WNOHANG)
            if waited == pid {
                return ProcessGroupCommandResult(
                    processGroupID: pid,
                    terminationStatus: decodedExitStatus(status)
                )
            }
            if waited < 0, errno != EINTR {
                throw ProcessGroupCommandError.wait(errno)
            }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                terminateChildGroupAndReap(pid)
                throw ProcessGroupCommandError.timedOut
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    /// Terminates a previously journaled process group. A mismatched leader
    /// start token means the PID was reused, so the new process is untouched.
    @discardableResult
    public static func terminateAndWait(
        processGroupID: Int32,
        expectedStartToken: String?,
        timeout: TimeInterval = 2
    ) -> Bool {
        guard processGroupID > 1 else { return true }

        if
            let expectedStartToken,
            let currentToken = ProcessIdentity.startToken(pid: processGroupID),
            currentToken != expectedStartToken
        {
            return true
        }

        if Darwin.kill(-processGroupID, SIGTERM) != 0, errno == ESRCH {
            return true
        }

        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if Darwin.kill(-processGroupID, 0) != 0, errno == ESRCH {
                return true
            }
            Thread.sleep(forTimeInterval: 0.02)
        }

        _ = Darwin.kill(-processGroupID, SIGKILL)
        let killDeadline = ProcessInfo.processInfo.systemUptime + 1
        while ProcessInfo.processInfo.systemUptime < killDeadline {
            if Darwin.kill(-processGroupID, 0) != 0, errno == ESRCH {
                return true
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return Darwin.kill(-processGroupID, 0) != 0 && errno == ESRCH
    }

    private static func terminateChildGroupAndReap(_ pid: pid_t) {
        _ = Darwin.kill(-pid, SIGKILL)
        _ = Darwin.kill(pid, SIGCONT)
        var status: Int32 = 0
        while Darwin.waitpid(pid, &status, 0) < 0, errno == EINTR {}
    }

    private static func decodedExitStatus(_ status: Int32) -> Int32 {
        let signal = status & 0x7F
        if signal == 0 {
            return (status >> 8) & 0xFF
        }
        return 128 + signal
    }
}
