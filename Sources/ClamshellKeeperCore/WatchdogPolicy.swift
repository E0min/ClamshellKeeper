import Foundation

public enum WatchdogTrigger: Equatable, Sendable {
    case parentExited
    case heartbeatExpired
    case deadlineReached
    case armingStalled
    case releasingStalled
}

public enum WatchdogPolicy {
    public static func trigger(
        lease: ManagedSessionLease,
        currentBootSessionID: String,
        nowUptime: TimeInterval,
        now: Date,
        parentIsAlive: Bool,
        heartbeatTimeout: TimeInterval = 5 * 60,
        armingTimeout: TimeInterval = 15,
        releasingTimeout: TimeInterval = 15
    ) -> WatchdogTrigger? {
        // A released lease is a verified-Off tombstone. It must never trigger
        // another Off command, even if its former owner has exited.
        guard lease.phase != .released else {
            return nil
        }

        guard lease.bootSessionID == currentBootSessionID else {
            return .parentExited
        }

        if !parentIsAlive {
            return .parentExited
        }

        if
            lease.deadlineUptime.map({ nowUptime >= $0 }) == true
            || lease.deadline.map({ now >= $0 }) == true
        {
            return .deadlineReached
        }

        if
            (lease.phase == .arming || lease.phase == .activating)
            && nowUptime - lease.phaseChangedAtUptime >= armingTimeout
        {
            return .armingStalled
        }

        if lease.phase == .releasing, nowUptime - lease.heartbeatUptime >= releasingTimeout {
            return .releasingStalled
        }

        if nowUptime - lease.heartbeatUptime >= heartbeatTimeout {
            return .heartbeatExpired
        }

        return nil
    }
}
