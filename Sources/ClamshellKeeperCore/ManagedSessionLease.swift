import Darwin
import Foundation

public enum ManagedSessionPhase: String, Codable, Sendable {
    case arming
    case activating
    case active
    case releasing
    case released
}

public struct ManagedSessionLease: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let id: UUID
    public var ownerPID: Int32
    /// Opaque process-start identity used to distinguish PID reuse.
    /// Legacy leases decode this as nil.
    public var ownerProcessStartToken: String?
    public var bootSessionID: String
    public var phase: ManagedSessionPhase
    public let createdAt: Date
    public let createdAtUptime: TimeInterval
    /// Monotonic time when `phase` last changed. Legacy leases fall back to
    /// `createdAtUptime`.
    public var phaseChangedAtUptime: TimeInterval
    /// Whether the app verified that disablesleep was Off before arming.
    /// Legacy leases decode this as nil and must not be treated as confirmed.
    public var baselineWasConfirmedOff: Bool?
    /// Suspended/active power-command process group. Persisted before the
    /// group is resumed so a replacement guardian can terminate it first.
    public var activationProcessGroupID: Int32?
    public var activationProcessStartToken: String?
    public var deadline: Date?
    public var deadlineUptime: TimeInterval?
    public var heartbeatUptime: TimeInterval

    public init(
        id: UUID = UUID(),
        ownerPID: Int32,
        ownerProcessStartToken: String? = nil,
        bootSessionID: String,
        phase: ManagedSessionPhase,
        createdAt: Date,
        createdAtUptime: TimeInterval,
        phaseChangedAtUptime: TimeInterval? = nil,
        baselineWasConfirmedOff: Bool? = nil,
        activationProcessGroupID: Int32? = nil,
        activationProcessStartToken: String? = nil,
        deadline: Date?,
        deadlineUptime: TimeInterval?,
        heartbeatUptime: TimeInterval
    ) {
        schemaVersion = Self.currentSchemaVersion
        self.id = id
        self.ownerPID = ownerPID
        self.ownerProcessStartToken = ownerProcessStartToken
        self.bootSessionID = bootSessionID
        self.phase = phase
        self.createdAt = createdAt
        self.createdAtUptime = createdAtUptime
        self.phaseChangedAtUptime = phaseChangedAtUptime ?? createdAtUptime
        self.baselineWasConfirmedOff = baselineWasConfirmedOff
        self.activationProcessGroupID = activationProcessGroupID
        self.activationProcessStartToken = activationProcessStartToken
        self.deadline = deadline
        self.deadlineUptime = deadlineUptime
        self.heartbeatUptime = heartbeatUptime
    }

    public mutating func transition(
        to phase: ManagedSessionPhase,
        atUptime uptime: TimeInterval
    ) {
        self.phase = phase
        phaseChangedAtUptime = uptime
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case ownerPID
        case ownerProcessStartToken
        case bootSessionID
        case phase
        case createdAt
        case createdAtUptime
        case phaseChangedAtUptime
        case baselineWasConfirmedOff
        case activationProcessGroupID
        case activationProcessStartToken
        case deadline
        case deadlineUptime
        case heartbeatUptime
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        id = try container.decode(UUID.self, forKey: .id)
        ownerPID = try container.decode(Int32.self, forKey: .ownerPID)
        ownerProcessStartToken = try container.decodeIfPresent(
            String.self,
            forKey: .ownerProcessStartToken
        )
        bootSessionID = try container.decode(String.self, forKey: .bootSessionID)
        phase = try container.decode(ManagedSessionPhase.self, forKey: .phase)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        createdAtUptime = try container.decode(TimeInterval.self, forKey: .createdAtUptime)
        phaseChangedAtUptime = try container.decodeIfPresent(
            TimeInterval.self,
            forKey: .phaseChangedAtUptime
        ) ?? createdAtUptime
        baselineWasConfirmedOff = try container.decodeIfPresent(
            Bool.self,
            forKey: .baselineWasConfirmedOff
        )
        activationProcessGroupID = try container.decodeIfPresent(
            Int32.self,
            forKey: .activationProcessGroupID
        )
        activationProcessStartToken = try container.decodeIfPresent(
            String.self,
            forKey: .activationProcessStartToken
        )
        deadline = try container.decodeIfPresent(Date.self, forKey: .deadline)
        deadlineUptime = try container.decodeIfPresent(
            TimeInterval.self,
            forKey: .deadlineUptime
        )
        heartbeatUptime = try container.decode(TimeInterval.self, forKey: .heartbeatUptime)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(ownerPID, forKey: .ownerPID)
        try container.encodeIfPresent(ownerProcessStartToken, forKey: .ownerProcessStartToken)
        try container.encode(bootSessionID, forKey: .bootSessionID)
        try container.encode(phase, forKey: .phase)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(createdAtUptime, forKey: .createdAtUptime)
        try container.encode(phaseChangedAtUptime, forKey: .phaseChangedAtUptime)
        try container.encodeIfPresent(baselineWasConfirmedOff, forKey: .baselineWasConfirmedOff)
        try container.encodeIfPresent(activationProcessGroupID, forKey: .activationProcessGroupID)
        try container.encodeIfPresent(activationProcessStartToken, forKey: .activationProcessStartToken)
        try container.encodeIfPresent(deadline, forKey: .deadline)
        try container.encodeIfPresent(deadlineUptime, forKey: .deadlineUptime)
        try container.encode(heartbeatUptime, forKey: .heartbeatUptime)
    }
}

/// Immutable lease observation used for a two-phase resolve operation.
/// Mutable lease metadata may change between snapshot and removal, but the
/// owning session identity must still match.
public struct ManagedSessionLeaseSnapshot: Equatable, Sendable {
    public let lease: ManagedSessionLease

    fileprivate init(lease: ManagedSessionLease) {
        self.lease = lease
    }
}

public enum LeaseStoreError: LocalizedError, Sendable {
    case leaseAlreadyExists
    case leaseChanged
    case invalidPhaseTransition(from: ManagedSessionPhase, to: ManagedSessionPhase)
    case invalidSchema(Int)
    case posix(operation: String, code: Int32)

    public var errorDescription: String? {
        switch self {
        case .leaseAlreadyExists:
            return "Another managed session lease already exists."
        case .leaseChanged:
            return "The managed session lease changed in another process."
        case .invalidPhaseTransition(let from, let to):
            return "Invalid managed session phase transition: \(from.rawValue) -> \(to.rawValue)."
        case .invalidSchema(let schema):
            return "Unsupported managed session lease schema: \(schema)."
        case .posix(let operation, let code):
            return "\(operation) failed: \(String(cString: strerror(code)))."
        }
    }
}

public enum SystemBootIdentifier {
    public static func current() -> String {
        var size = 0
        if sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 {
            var buffer = [CChar](repeating: 0, count: size)
            if sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 {
                return String(cString: buffer)
            }
        }

        let approximateBoot = Date().timeIntervalSince1970 - ProcessInfo.processInfo.systemUptime
        return "boot-\(Int(approximateBoot.rounded()))"
    }
}

public final class ManagedSessionStore: @unchecked Sendable {
    public static var defaultLeaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClamshellKeeper", isDirectory: true)
            .appendingPathComponent("managed-session.json", isDirectory: false)
    }

    public let leaseURL: URL
    private let lockURL: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(leaseURL: URL, fileManager: FileManager = .default) {
        self.leaseURL = leaseURL
        lockURL = leaseURL.deletingPathExtension().appendingPathExtension("lock")
        self.fileManager = fileManager

        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970

        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
    }

    public func load() throws -> ManagedSessionLease? {
        try withLock { try loadUnlocked() }
    }

    public func create(_ lease: ManagedSessionLease) throws {
        try withLock {
            guard try loadUnlocked() == nil else {
                throw LeaseStoreError.leaseAlreadyExists
            }
            try writeUnlocked(lease)
        }
    }

    public func update(_ lease: ManagedSessionLease) throws {
        try withLock {
            guard let current = try loadUnlocked() else {
                throw LeaseStoreError.leaseChanged
            }
            try validateUpdate(from: current, to: lease, allowActivationProcessGroupChange: false)
            try writeUnlocked(lease)
        }
    }

    /// Atomically reloads, identity-checks, mutates, validates, and writes one
    /// lease. Callers cannot erase newer phase or process-group metadata by
    /// writing a stale in-memory copy.
    @discardableResult
    public func mutateIfCurrent(
        matching expected: ManagedSessionLease,
        allowActivationProcessGroupChange: Bool = false,
        _ mutation: (inout ManagedSessionLease) throws -> Void
    ) throws -> ManagedSessionLease {
        try withLock {
            guard let current = try loadUnlocked(), sameIdentity(current, expected) else {
                throw LeaseStoreError.leaseChanged
            }

            var updated = current
            try mutation(&updated)
            try validateUpdate(
                from: current,
                to: updated,
                allowActivationProcessGroupChange: allowActivationProcessGroupChange
            )
            try writeUnlocked(updated)
            return updated
        }
    }

    public func remove(matching id: UUID) throws {
        try withLock {
            guard let current = try loadUnlocked() else { return }
            guard current.id == id else {
                throw LeaseStoreError.leaseChanged
            }
            try removeUnlocked()
        }
    }

    /// Captures the current lease under the cross-process lock. When a process
    /// start token is supplied, a reused PID cannot match the lease.
    public func snapshotIfCurrent(
        id: UUID,
        ownerPID: Int32,
        ownerProcessStartToken: String? = nil
    ) throws -> ManagedSessionLeaseSnapshot? {
        try withLock {
            guard
                let current = try loadUnlocked(),
                current.id == id,
                current.ownerPID == ownerPID,
                ownerProcessStartToken.map({ current.ownerProcessStartToken == $0 }) ?? true
            else {
                return nil
            }

            return ManagedSessionLeaseSnapshot(lease: current)
        }
    }

    /// Removes a lease only if the owning session has not changed since the
    /// snapshot. Phase, deadline, and heartbeat updates do not invalidate it.
    @discardableResult
    public func removeIfCurrent(_ snapshot: ManagedSessionLeaseSnapshot) throws -> Bool {
        try withLock {
            guard
                let current = try loadUnlocked(),
                current.id == snapshot.lease.id,
                current.ownerPID == snapshot.lease.ownerPID,
                current.ownerProcessStartToken == snapshot.lease.ownerProcessStartToken,
                current.bootSessionID == snapshot.lease.bootSessionID,
                current.createdAtUptime == snapshot.lease.createdAtUptime
            else {
                return false
            }

            try removeUnlocked()
            return true
        }
    }

    /// Runs an emergency action against a stable snapshot without holding the
    /// cross-process lock. Returning true requests a revalidated removal.
    @discardableResult
    public func resolveIfCurrent(
        id: UUID,
        ownerPID: Int32,
        ownerProcessStartToken: String? = nil,
        action: (ManagedSessionLease) throws -> Bool
    ) throws -> Bool {
        guard let snapshot = try snapshotIfCurrent(
            id: id,
            ownerPID: ownerPID,
            ownerProcessStartToken: ownerProcessStartToken
        ) else {
            return false
        }

        if try action(snapshot.lease) {
            _ = try removeIfCurrent(snapshot)
        }
        return true
    }

    private func loadUnlocked() throws -> ManagedSessionLease? {
        guard fileManager.fileExists(atPath: leaseURL.path) else {
            return nil
        }

        let lease = try decoder.decode(ManagedSessionLease.self, from: Data(contentsOf: leaseURL))
        guard lease.schemaVersion == ManagedSessionLease.currentSchemaVersion else {
            throw LeaseStoreError.invalidSchema(lease.schemaVersion)
        }
        return lease
    }

    private func validateUpdate(
        from current: ManagedSessionLease,
        to updated: ManagedSessionLease,
        allowActivationProcessGroupChange: Bool
    ) throws {
        guard sameIdentity(current, updated) else {
            throw LeaseStoreError.leaseChanged
        }
        guard Self.phaseTransitionAllowed(from: current.phase, to: updated.phase) else {
            throw LeaseStoreError.invalidPhaseTransition(from: current.phase, to: updated.phase)
        }

        let currentGroup = (current.activationProcessGroupID, current.activationProcessStartToken)
        let updatedGroup = (updated.activationProcessGroupID, updated.activationProcessStartToken)
        let groupChanged = currentGroup.0 != updatedGroup.0 || currentGroup.1 != updatedGroup.1
        guard allowActivationProcessGroupChange || !groupChanged else {
            throw LeaseStoreError.leaseChanged
        }
        guard (updatedGroup.0 == nil) == (updatedGroup.1 == nil) else {
            throw LeaseStoreError.leaseChanged
        }
    }

    private func sameIdentity(_ lhs: ManagedSessionLease, _ rhs: ManagedSessionLease) -> Bool {
        lhs.id == rhs.id
            && lhs.ownerPID == rhs.ownerPID
            && lhs.ownerProcessStartToken == rhs.ownerProcessStartToken
            && lhs.bootSessionID == rhs.bootSessionID
            && lhs.createdAtUptime == rhs.createdAtUptime
    }

    private static func phaseTransitionAllowed(
        from: ManagedSessionPhase,
        to: ManagedSessionPhase
    ) -> Bool {
        if from == to { return true }
        switch (from, to) {
        case (.arming, .activating), (.arming, .releasing), (.arming, .released),
             (.activating, .active), (.activating, .releasing), (.activating, .released),
             (.active, .releasing), (.active, .released),
             (.releasing, .released):
            return true
        default:
            return false
        }
    }

    private func writeUnlocked(_ lease: ManagedSessionLease) throws {
        let directory = leaseURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

        var data = try encoder.encode(lease)
        data.append(0x0A)

        let temporaryURL = directory.appendingPathComponent(".managed-session.\(UUID().uuidString).tmp")
        guard fileManager.createFile(
            atPath: temporaryURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw LeaseStoreError.posix(operation: "create lease", code: errno)
        }

        do {
            let handle = try FileHandle(forWritingTo: temporaryURL)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()

            guard Darwin.rename(temporaryURL.path, leaseURL.path) == 0 else {
                throw LeaseStoreError.posix(operation: "replace lease", code: errno)
            }
            try syncDirectory(directory)
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            throw error
        }
    }

    private func removeUnlocked() throws {
        guard fileManager.fileExists(atPath: leaseURL.path) else { return }
        guard Darwin.unlink(leaseURL.path) == 0 else {
            throw LeaseStoreError.posix(operation: "remove lease", code: errno)
        }
        try syncDirectory(leaseURL.deletingLastPathComponent())
    }

    private func withLock<T>(_ body: () throws -> T) throws -> T {
        let directory = lockURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

        let descriptor = Darwin.open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            throw LeaseStoreError.posix(operation: "open lease lock", code: errno)
        }
        defer { Darwin.close(descriptor) }
        guard Darwin.fchmod(descriptor, S_IRUSR | S_IWUSR) == 0 else {
            throw LeaseStoreError.posix(operation: "secure lease lock", code: errno)
        }

        guard Darwin.lockf(descriptor, F_LOCK, 0) == 0 else {
            throw LeaseStoreError.posix(operation: "lock lease", code: errno)
        }
        defer { Darwin.lockf(descriptor, F_ULOCK, 0) }

        return try body()
    }

    private func syncDirectory(_ directory: URL) throws {
        let descriptor = Darwin.open(directory.path, O_RDONLY)
        guard descriptor >= 0 else {
            throw LeaseStoreError.posix(operation: "open lease directory", code: errno)
        }
        defer { Darwin.close(descriptor) }

        guard Darwin.fsync(descriptor) == 0 else {
            throw LeaseStoreError.posix(operation: "sync lease directory", code: errno)
        }
    }
}
