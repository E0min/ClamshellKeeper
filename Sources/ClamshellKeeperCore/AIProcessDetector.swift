import Foundation

public struct AIProcess: Equatable, Sendable {
    public let pid: Int
    public let command: String

    public init(pid: Int, command: String) {
        self.pid = pid
        self.command = command
    }
}

public enum AIProcessDetector {
    private static let scriptRuntimes: Set<String> = [
        "node", "npm", "npx", "bun", "deno"
    ]

    public static func processes(in output: String) -> [AIProcess] {
        output
            .split(whereSeparator: \.isNewline)
            .compactMap(parseProcessLine)
            .filter { isAICommand($0.command) }
    }

    public static func parseProcessLine(_ line: Substring) -> AIProcess? {
        let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard fields.count == 2, let pid = Int(fields[0]) else {
            return nil
        }

        return AIProcess(pid: pid, command: String(fields[1]))
    }

    public static func isAICommand(_ command: String) -> Bool {
        let lowercased = command.lowercased()
        guard !lowercased.contains("clamshellkeeper") else {
            return false
        }

        // Exclude desktop-app internals. Codex.app, Claude.app and their
        // helpers can stay alive long after a CLI job finishes.
        if lowercased.contains(".app/contents/") {
            return false
        }

        let executable = executableName(from: command)
        if executable == "codex" || executable == "claude" || executable == "claude-code" {
            return true
        }

        guard scriptRuntimes.contains(executable) else {
            return false
        }

        return lowercased.contains("@openai/codex")
            || lowercased.contains("@anthropic-ai/claude-code")
            || lowercased.contains("/node_modules/.bin/codex")
            || lowercased.contains("/node_modules/.bin/claude")
    }

    public static func executableName(from command: String) -> String {
        guard let firstToken = command.split(whereSeparator: \.isWhitespace).first else {
            return ""
        }

        let trimmed = String(firstToken).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return URL(fileURLWithPath: trimmed).lastPathComponent.lowercased()
    }
}
