import Darwin
import Foundation

/// Combines PID liveness with the process start time so a recycled PID cannot
/// impersonate the app process that originally created a managed lease.
public enum ProcessIdentity {
    public static func startToken(pid: Int32) -> String? {
        guard pid > 0 else { return nil }

        var processInfo = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        let result = mib.withUnsafeMutableBufferPointer { pointer in
            sysctl(pointer.baseAddress, u_int(pointer.count), &processInfo, &size, nil, 0)
        }
        guard result == 0, size >= MemoryLayout<kinfo_proc>.stride else {
            return nil
        }

        let started = processInfo.kp_proc.p_starttime
        return "\(started.tv_sec):\(started.tv_usec)"
    }

    public static func isAlive(pid: Int32, expectedStartToken: String?) -> Bool {
        let signalResult = Darwin.kill(pid, 0)
        guard signalResult == 0 || errno == EPERM else {
            return false
        }

        guard let expectedStartToken else {
            // Backward-compatible conservative handling for pre-token leases.
            return true
        }
        return startToken(pid: pid) == expectedStartToken
    }
}
