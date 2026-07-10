import Darwin
import Foundation

public struct CommandResult: Sendable {
    public let status: Int32
    public let stdout: String
    public let stderr: String

    public init(status: Int32, stdout: String, stderr: String) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }

    public var output: String {
        [stdout, stderr]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n")
    }
}

public enum CommandError: LocalizedError, Sendable {
    case failed(CommandResult)
    case timedOut(executable: String, seconds: TimeInterval)

    public var errorDescription: String? {
        switch self {
        case .failed(let result):
            return result.output.isEmpty ? "Command failed with status \(result.status)." : result.output
        case .timedOut(let executable, let seconds):
            return "\(URL(fileURLWithPath: executable).lastPathComponent) timed out after \(seconds.formatted()) seconds."
        }
    }
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()

    func store(_ data: Data) {
        lock.lock()
        storage = data
        lock.unlock()
    }

    func value() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

public enum CommandRunner {
    public static let defaultTimeout: TimeInterval = 10
    public static let maximumCapturedBytesPerStream = 1_048_576

    @discardableResult
    public static func run(
        _ executable: String,
        _ arguments: [String],
        timeout: TimeInterval? = defaultTimeout
    ) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()

        // The child has its own descriptors after launch. Closing the parent's
        // write ends guarantees the readers receive EOF when the child exits.
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        let stdoutData = LockedData()
        let stderrData = LockedData()
        let readers = DispatchGroup()

        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutData.store(drain(stdoutPipe.fileHandleForReading))
            readers.leave()
        }

        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrData.store(drain(stderrPipe.fileHandleForReading))
            readers.leave()
        }

        var didTimeOut = false
        if let timeout {
            if exited.wait(timeout: .now() + timeout) == .timedOut {
                didTimeOut = true
                process.terminate()
                if exited.wait(timeout: .now() + 1) == .timedOut {
                    Darwin.kill(process.processIdentifier, SIGKILL)
                    _ = exited.wait(timeout: .now() + 1)
                }
            }
        } else {
            exited.wait()
        }

        readers.wait()

        if didTimeOut {
            throw CommandError.timedOut(executable: executable, seconds: timeout ?? 0)
        }

        return CommandResult(
            status: process.terminationStatus,
            stdout: String(decoding: stdoutData.value(), as: UTF8.self),
            stderr: String(decoding: stderrData.value(), as: UTF8.self)
        )
    }

    private static func drain(_ handle: FileHandle) -> Data {
        var captured = Data()
        var truncated = false

        while true {
            let chunk = handle.readData(ofLength: 64 * 1024)
            guard !chunk.isEmpty else { break }

            let remaining = maximumCapturedBytesPerStream - captured.count
            if remaining > 0 {
                captured.append(chunk.prefix(remaining))
            }
            if chunk.count > remaining {
                truncated = true
            }
        }

        if truncated, let marker = "\n[output truncated]\n".data(using: .utf8) {
            captured.append(marker)
        }
        return captured
    }

    @discardableResult
    public static func runChecked(
        _ executable: String,
        _ arguments: [String],
        timeout: TimeInterval? = defaultTimeout
    ) throws -> CommandResult {
        let result = try run(executable, arguments, timeout: timeout)
        guard result.status == 0 else {
            throw CommandError.failed(result)
        }
        return result
    }
}
