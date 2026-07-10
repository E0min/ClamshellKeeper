import Foundation

public enum TimerChoice: String, CaseIterable, Codable, Sendable {
    case oneHour
    case twoHours
    case threeHours
    case fourHours
    case untilOff

    public var title: String {
        switch self {
        case .oneHour: return "1h"
        case .twoHours: return "2h"
        case .threeHours: return "3h"
        case .fourHours: return "4h"
        case .untilOff: return "Until Off"
        }
    }

    public var storageValue: String { rawValue }

    public var interval: TimeInterval? {
        switch self {
        case .oneHour: return 60 * 60
        case .twoHours: return 2 * 60 * 60
        case .threeHours: return 3 * 60 * 60
        case .fourHours: return 4 * 60 * 60
        case .untilOff: return nil
        }
    }

    public static func stored(_ value: String) -> TimerChoice? {
        allCases.first { $0.storageValue == value || $0.title == value }
    }
}

public enum SessionTimer {
    public static func deadline(for choice: TimerChoice, now: Date) -> Date? {
        choice.interval.map(now.addingTimeInterval)
    }

    public static func remaining(until deadline: Date, now: Date) -> TimeInterval {
        max(0, deadline.timeIntervalSince(now))
    }
}
