import Foundation

public enum PowerState: Equatable, Sendable {
    case on
    case off
    case unknown

    public var isOn: Bool {
        self == .on
    }
}

public enum SleepDisabledParser {
    public static func parse(_ output: String) -> Bool? {
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 2 else { continue }

            let key = fields[0].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            guard key == "SleepDisabled" || key == "disablesleep" else { continue }

            let value = fields[fields.count - 1]
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                .lowercased()

            switch value {
            case "1", "yes", "true":
                return true
            case "0", "no", "false":
                return false
            default:
                continue
            }
        }

        return nil
    }
}

public enum SudoersRuleVerifier {
    public static func hasExactManagedPowerRule(in output: String, pmsetPath: String = "/usr/bin/pmset") -> Bool {
        let exactRule = "(root) NOPASSWD: \(pmsetPath) -a disablesleep 1, \(pmsetPath) -a disablesleep 0"
        return output.split(whereSeparator: \.isNewline).contains { line in
            line.split(whereSeparator: \.isWhitespace).joined(separator: " ") == exactRule
        }
    }
}
