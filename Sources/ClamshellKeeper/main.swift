import AppKit
import CoreGraphics
import Foundation
import IOKit.graphics
import IOKit.ps
import IOKit.pwr_mgt
import ServiceManagement
import UserNotifications

private enum Constants {
    static let appName = "ClamshellKeeper"
    static let sudoersPath = "/private/etc/sudoers.d/clamshellkeeper"
    static let pmset = "/usr/bin/pmset"
    static let sudo = "/usr/bin/sudo"
    static let osascript = "/usr/bin/osascript"
    static let ps = "/bin/ps"
    static let visudo = "/usr/sbin/visudo"
    static let batteryFloor = 20
    static let aiAutoOffGrace: TimeInterval = 5 * 60
    static let refreshInterval: TimeInterval = 30
    static let aiPollInterval: TimeInterval = 60
    static let privilegeHelperStatusTTL: TimeInterval = 5 * 60
    static let displayIdleResleepDelay: TimeInterval = 60
    static let displayActivityTimestampTolerance: TimeInterval = 1
    static let dimmedBrightness: Float = 0
    static let recoveryCommand = "sudo /usr/bin/pmset -a disablesleep 0"
}

private enum DefaultsKey {
    static let selectedTimer = "selectedTimer"
    static let batterySafetyEnabled = "batterySafetyEnabled"
    static let aiAutoOffEnabled = "aiAutoOffEnabled"
    static let sleepDisplaysOnStart = "sleepDisplaysOnStart"
    static let sessionOwned = "sessionOwned"
}

private enum PowerState {
    case on
    case off
    case unknown

    var isOn: Bool {
        self == .on
    }
}

private enum PrivilegeHelperStatus {
    case unknown
    case installed
    case missing

    var isInstalled: Bool {
        self == .installed
    }

    var menuTitle: String {
        switch self {
        case .unknown:
            return "Privilege Helper: Checking..."
        case .installed:
            return "Privilege Helper: Installed"
        case .missing:
            return "Install Privilege Helper"
        }
    }
}

private struct RefreshSnapshot {
    let powerState: PowerState?
    let aiProcessCount: Int?
    let aiProcessCheckFailed: Bool
}

private enum AIAutoOffAction {
    case none
    case turnOff(String)
}

private struct CommandResult {
    let status: Int32
    let stdout: String
    let stderr: String

    var output: String {
        [stdout, stderr].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n")
    }
}

private enum CommandError: LocalizedError {
    case failed(CommandResult)
    case outputDecoding

    var errorDescription: String? {
        switch self {
        case .failed(let result):
            return result.output.isEmpty ? "Command failed with status \(result.status)." : result.output
        case .outputDecoding:
            return "Could not decode command output."
        }
    }
}

private enum PowerError: LocalizedError {
    case stateDidNotApply(expected: Bool)

    var errorDescription: String? {
        switch self {
        case .stateDidNotApply(let expected):
            return "SleepDisabled did not change to \(expected ? "On" : "Off")."
        }
    }
}

private final class Shell {
    @discardableResult
    static func run(_ launchPath: String, _ arguments: [String], input: String? = nil) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        if let input {
            let stdin = Pipe()
            process.standardInput = stdin
            try process.run()
            if let data = input.data(using: .utf8) {
                stdin.fileHandleForWriting.write(data)
            }
            try? stdin.fileHandleForWriting.close()
        } else {
            try process.run()
        }

        process.waitUntilExit()

        let stdoutData = stdout.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderr.fileHandleForReading.readDataToEndOfFile()

        guard
            let stdoutText = String(data: stdoutData, encoding: .utf8),
            let stderrText = String(data: stderrData, encoding: .utf8)
        else {
            throw CommandError.outputDecoding
        }

        return CommandResult(status: process.terminationStatus, stdout: stdoutText, stderr: stderrText)
    }

    static func runChecked(_ launchPath: String, _ arguments: [String], input: String? = nil) throws -> CommandResult {
        let result = try run(launchPath, arguments, input: input)
        guard result.status == 0 else {
            throw CommandError.failed(result)
        }
        return result
    }
}

private extension String {
    var appleScriptQuoted: String {
        "\"" + replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    var singleQuotedShell: String {
        "'" + replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}

private final class PowerController {
    private var idleAssertion: IOPMAssertionID = 0
    private var systemAssertion: IOPMAssertionID = 0

    func readSleepDisabled() -> PowerState {
        if let ioreg = try? Shell.runChecked("/usr/sbin/ioreg", ["-r", "-k", "SleepDisabled", "-d", "1"]).stdout {
            if let parsed = Self.parseSleepDisabled(from: ioreg) {
                return parsed ? .on : .off
            }
        }

        if let pmset = try? Shell.runChecked(Constants.pmset, ["-g"]).stdout {
            if let parsed = Self.parseSleepDisabled(from: pmset) {
                return parsed ? .on : .off
            }
        }

        return .unknown
    }

    func setSleepDisabled(_ enabled: Bool) throws {
        do {
            _ = try Shell.runChecked(Constants.sudo, ["-n", Constants.pmset, "-a", "disablesleep", enabled ? "1" : "0"])
        } catch {
            try runWithAdministratorPrivileges("\(Constants.pmset) -a disablesleep \(enabled ? "1" : "0")")
        }

        try waitForSleepDisabled(enabled)

        if enabled {
            ensureAssertions()
        } else {
            releaseAssertions()
        }
    }

    func ensureAssertions() {
        let reason = "ClamshellKeeper is active" as CFString
        if idleAssertion == 0 {
            IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason,
                &idleAssertion
            )
        }

        if systemAssertion == 0 {
            IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason,
                &systemAssertion
            )
        }
    }

    func releaseAssertions() {
        if idleAssertion != 0 {
            IOPMAssertionRelease(idleAssertion)
            idleAssertion = 0
        }

        if systemAssertion != 0 {
            IOPMAssertionRelease(systemAssertion)
            systemAssertion = 0
        }
    }

    func installSudoersRule() throws {
        let username = NSUserName()
        let sudoers = "\(username) ALL=(root) NOPASSWD: \(Constants.pmset) -a disablesleep 1, \(Constants.pmset) -a disablesleep 0\n"

        let script = """
        set -e
        tmp=$(/usr/bin/mktemp /tmp/clamshellkeeper.XXXXXX)
        /bin/echo \(sudoers.singleQuotedShell) > "$tmp"
        \(Constants.visudo) -cf "$tmp"
        /bin/mkdir -p /private/etc/sudoers.d
        /bin/cp "$tmp" \(Constants.sudoersPath.singleQuotedShell)
        /usr/sbin/chown root:wheel \(Constants.sudoersPath.singleQuotedShell)
        /bin/chmod 0440 \(Constants.sudoersPath.singleQuotedShell)
        /bin/rm -f "$tmp"
        """

        try runWithAdministratorPrivileges(script)
    }

    func sudoersRuleInstalled() -> Bool {
        sudoCanRunDisableSleep("1") && sudoCanRunDisableSleep("0")
    }

    private static func parseSleepDisabled(from output: String) -> Bool? {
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

    private func sudoCanRunDisableSleep(_ value: String) -> Bool {
        let result = try? Shell.run(Constants.sudo, ["-n", "-l", Constants.pmset, "-a", "disablesleep", value])
        return result?.status == 0
    }

    private func waitForSleepDisabled(_ expected: Bool) throws {
        for _ in 0..<20 {
            if readSleepDisabled() == (expected ? .on : .off) {
                return
            }
            Thread.sleep(forTimeInterval: 0.1)
        }

        throw PowerError.stateDidNotApply(expected: expected)
    }

    private func runWithAdministratorPrivileges(_ shellScript: String) throws {
        let appleScript = "do shell script \(shellScript.appleScriptQuoted) with administrator privileges"
        _ = try Shell.runChecked(Constants.osascript, ["-e", appleScript])
    }
}

private struct BatteryState {
    let percentage: Int?
    let isCharging: Bool
    let isOnBattery: Bool

    var label: String {
        guard let percentage else { return "Battery: Unknown" }
        return isOnBattery ? "Battery: \(percentage)%" : "Power: AC (\(percentage)%)"
    }
}

private final class BatteryReader {
    func current() -> BatteryState {
        guard
            let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return BatteryState(percentage: nil, isCharging: false, isOnBattery: false)
        }

        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }

            let type = description[kIOPSTypeKey] as? String
            guard type == kIOPSInternalBatteryType else {
                continue
            }

            let current = description[kIOPSCurrentCapacityKey] as? Int
            let max = description[kIOPSMaxCapacityKey] as? Int
            let percentage = current.flatMap { currentValue in
                max.flatMap { maxValue in
                    maxValue > 0 ? Int(round((Double(currentValue) / Double(maxValue)) * 100)) : nil
                }
            }

            let powerState = description[kIOPSPowerSourceStateKey] as? String
            let isCharging = (description[kIOPSIsChargingKey] as? Bool) ?? false
            return BatteryState(
                percentage: percentage,
                isCharging: isCharging,
                isOnBattery: powerState == kIOPSBatteryPowerValue
            )
        }

        return BatteryState(percentage: nil, isCharging: false, isOnBattery: false)
    }
}

private final class DisplayController {
    private let lock = NSLock()
    private var brightnessBeforeDim: [UInt64: Float] = [:]

    func sleepDisplaysOrDimFallback() {
        do {
            _ = try Shell.runChecked(Constants.pmset, ["displaysleepnow"])
        } catch {
            dimDisplays()
        }
    }

    func restoreBrightness() {
        lock.lock()
        defer { lock.unlock() }

        guard !brightnessBeforeDim.isEmpty else {
            return
        }

        for service in displayServices() {
            defer { IOObjectRelease(service) }
            guard let id = registryID(for: service), let brightness = brightnessBeforeDim[id] else {
                continue
            }

            IODisplaySetFloatParameter(
                service,
                0,
                kIODisplayBrightnessKey as NSString,
                min(max(brightness, 0), 1)
            )
        }

        brightnessBeforeDim.removeAll()
    }

    private func dimDisplays() {
        lock.lock()
        defer { lock.unlock() }

        for service in displayServices() {
            defer { IOObjectRelease(service) }

            guard let id = registryID(for: service) else {
                continue
            }

            if brightnessBeforeDim[id] == nil {
                var brightness: Float = 0
                let readResult = IODisplayGetFloatParameter(
                    service,
                    0,
                    kIODisplayBrightnessKey as NSString,
                    &brightness
                )
                guard readResult == KERN_SUCCESS else {
                    continue
                }
                brightnessBeforeDim[id] = min(max(brightness, 0), 1)
            }

            IODisplaySetFloatParameter(
                service,
                0,
                kIODisplayBrightnessKey as NSString,
                Constants.dimmedBrightness
            )
        }
    }

    private func displayServices() -> [io_service_t] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("IODisplayConnect"),
            &iterator
        ) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var services: [io_service_t] = []
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else {
                break
            }
            services.append(service)
        }

        return services
    }

    private func registryID(for service: io_service_t) -> UInt64? {
        var id: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS else {
            return nil
        }
        return id
    }
}

private struct UserInputMonitor {
    func idleTime() -> TimeInterval? {
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .null)
        guard idle.isFinite, idle >= 0 else {
            return nil
        }

        return min(idle, ProcessInfo.processInfo.systemUptime)
    }

    func lastActivityUptime() -> TimeInterval? {
        guard let idle = idleTime() else {
            return nil
        }

        return max(0, ProcessInfo.processInfo.systemUptime - idle)
    }
}

private enum TimerChoice: CaseIterable {
    case oneHour
    case twoHours
    case threeHours
    case fourHours
    case untilOff

    var title: String {
        switch self {
        case .oneHour: return "1h"
        case .twoHours: return "2h"
        case .threeHours: return "3h"
        case .fourHours: return "4h"
        case .untilOff: return "Until Off"
        }
    }

    var storageValue: String {
        switch self {
        case .oneHour: return "oneHour"
        case .twoHours: return "twoHours"
        case .threeHours: return "threeHours"
        case .fourHours: return "fourHours"
        case .untilOff: return "untilOff"
        }
    }

    var interval: TimeInterval? {
        switch self {
        case .oneHour: return 60 * 60
        case .twoHours: return 2 * 60 * 60
        case .threeHours: return 3 * 60 * 60
        case .fourHours: return 4 * 60 * 60
        case .untilOff: return nil
        }
    }

    static func stored(_ value: String) -> TimerChoice? {
        allCases.first { $0.storageValue == value || $0.title == value }
    }
}

private struct AIProcess {
    let pid: Int
    let command: String
}

private final class AIProcessReader {
    func runningAIProcesses() throws -> [AIProcess] {
        let result = try Shell.runChecked(Constants.ps, ["-axo", "pid=,command="])
        return result.stdout
            .split(whereSeparator: \.isNewline)
            .compactMap(Self.parseProcessLine)
            .filter { Self.isAICommand($0.command) }
    }

    private static func parseProcessLine(_ line: Substring) -> AIProcess? {
        let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard
            fields.count == 2,
            let pid = Int(fields[0])
        else {
            return nil
        }

        return AIProcess(pid: pid, command: String(fields[1]))
    }

    private static func isAICommand(_ command: String) -> Bool {
        let lowercased = command.lowercased()
        guard !lowercased.contains("clamshellkeeper") else {
            return false
        }

        if lowercased.contains(".app/contents/macos/") {
            return false
        }

        let executable = executableName(from: command)
        if executable == "codex" || executable == "claude" || executable == "claude-code" {
            return true
        }

        if lowercased.contains("@anthropic-ai/claude-code") || lowercased.contains("claude-code") {
            return true
        }

        if lowercased.contains("/claude ") || lowercased.hasSuffix("/claude") {
            return true
        }

        if lowercased.contains("@openai/codex") || lowercased.contains("/codex ") || lowercased.hasSuffix("/codex") {
            return true
        }

        return false
    }

    private static func executableName(from command: String) -> String {
        guard let firstToken = command.split(whereSeparator: \.isWhitespace).first else {
            return ""
        }

        let trimmed = String(firstToken).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return URL(fileURLWithPath: trimmed).lastPathComponent.lowercased()
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let power = PowerController()
    private let batteryReader = BatteryReader()
    private let displayController = DisplayController()
    private let userInputMonitor = UserInputMonitor()
    private let aiProcessReader = AIProcessReader()
    private let refreshQueue = DispatchQueue(label: "dev.blocks.ClamshellKeeper.refresh")
    private lazy var timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
    private lazy var menuBarIcon: NSImage? = {
        guard
            let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
            let image = NSImage(contentsOf: url)
        else {
            return nil
        }

        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = false
        return image
    }()

    private var busy = false
    private var observedSleepDisabled = PowerState.unknown
    private var sessionOwned = false
    private var batterySafetyEnabled = true
    private var aiAutoOffEnabled = true
    private var sleepDisplaysOnStart = true
    private var selectedTimer = TimerChoice.threeHours
    private var autoOffTimer: Timer?
    private var autoOffDeadline: Date?
    private var refreshTimer: Timer?
    private var refreshInFlight = false
    private var privilegeHelperRefreshInFlight = false
    private var privilegeHelperStatus = PrivilegeHelperStatus.unknown
    private var privilegeHelperStatusCheckedAt: Date?
    private var lastAICheckAt: Date?
    private var aiHasSeenJob = false
    private var aiMissingSince: Date?
    private var aiLastProcessCount = 0
    private var aiProcessCheckFailed = false
    private var displaySleepNotBeforeUptime: TimeInterval?
    private var lastDisplaySleepActivityUptime: TimeInterval?
    private var pendingTurnOffReason: String?

    private let statusMenuItem = NSMenuItem(title: "Status: Checking...", action: nil, keyEquivalent: "")
    private let batteryMenuItem = NSMenuItem(title: "Battery: Checking...", action: nil, keyEquivalent: "")
    private let toggleMenuItem = NSMenuItem(title: "Turn On", action: #selector(toggle), keyEquivalent: "")
    private let timerMenuItem = NSMenuItem(title: "Timer", action: nil, keyEquivalent: "")
    private let aiAutoOffMenuItem = NSMenuItem(title: "AI Auto-Off: On", action: #selector(toggleAIAutoOff), keyEquivalent: "")
    private let aiStatusMenuItem = NSMenuItem(title: "AI: Waiting", action: nil, keyEquivalent: "")
    private let sleepDisplaysMenuItem = NSMenuItem(title: "Sleep Display While On: On", action: #selector(toggleSleepDisplaysOnStart), keyEquivalent: "")
    private let setupMenuItem = NSMenuItem(title: "Install Privilege Helper", action: #selector(installPrivileges), keyEquivalent: "")
    private let batterySafetyMenuItem = NSMenuItem(title: "Battery Safety: On", action: #selector(toggleBatterySafety), keyEquivalent: "")
    private let copyRecoveryCommandMenuItem = NSMenuItem(title: "Copy Recovery Command", action: #selector(copyRecoveryCommand), keyEquivalent: "")
    private let launchAtLoginMenuItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")

    private var isKeepAwakeOn: Bool {
        observedSleepDisabled == .on
    }

    private var ownsActiveSession: Bool {
        sessionOwned && observedSleepDisabled == .on
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        requestNotificationPermission()
        loadPreferences()
        configureStatusItem()
        buildMenu()
        refreshFromSystem(forcePower: true, forceAI: false)
        refreshPrivilegeHelperStatus(force: true)
        startRefreshTimer()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if sessionOwned {
            try? power.setSleepDisabled(false)
        }
        displayController.restoreBrightness()
        power.releaseAssertions()
    }

    private func configureStatusItem() {
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem.menu = menu
    }

    private func buildMenu() {
        menu.delegate = self
        statusMenuItem.isEnabled = false
        batteryMenuItem.isEnabled = false
        aiStatusMenuItem.isEnabled = false

        toggleMenuItem.target = self
        aiAutoOffMenuItem.target = self
        sleepDisplaysMenuItem.target = self
        setupMenuItem.target = self
        batterySafetyMenuItem.target = self
        copyRecoveryCommandMenuItem.target = self
        launchAtLoginMenuItem.target = self

        menu.addItem(statusMenuItem)
        menu.addItem(batteryMenuItem)
        menu.addItem(.separator())
        menu.addItem(toggleMenuItem)

        let timerMenu = NSMenu()
        for choice in TimerChoice.allCases {
            let item = NSMenuItem(title: choice.title, action: #selector(selectTimer(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.storageValue
            timerMenu.addItem(item)
        }
        timerMenuItem.submenu = timerMenu
        menu.addItem(timerMenuItem)

        menu.addItem(aiAutoOffMenuItem)
        menu.addItem(aiStatusMenuItem)
        menu.addItem(sleepDisplaysMenuItem)
        menu.addItem(batterySafetyMenuItem)
        menu.addItem(.separator())
        menu.addItem(setupMenuItem)
        menu.addItem(copyRecoveryCommandMenuItem)
        menu.addItem(launchAtLoginMenuItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q"))

        updateMenu()
    }

    @objc private func statusItemClicked() {
        refreshFromSystem(forcePower: true, forceAI: true)
    }

    func menuWillOpen(_ menu: NSMenu) {
        refreshFromSystem(forcePower: true, forceAI: true)
        refreshPrivilegeHelperStatus(force: false)
    }

    @objc private func toggle() {
        setActive(!isKeepAwakeOn, reason: nil)
    }

    @objc private func installPrivileges() {
        runAsync {
            try self.power.installSudoersRule()
        } completion: { result in
            switch result {
            case .success:
                self.privilegeHelperStatus = .installed
                self.privilegeHelperStatusCheckedAt = Date()
                self.showNotification(title: Constants.appName, body: "Privilege helper installed.")
            case .failure(let error):
                self.refreshPrivilegeHelperStatus(force: true)
                self.showAlert(title: "Privilege setup failed", message: error.localizedDescription)
            }
            self.refreshFromSystem(forcePower: true, forceAI: false)
        }
    }

    @objc private func toggleBatterySafety() {
        batterySafetyEnabled.toggle()
        savePreferences()
        updateMenu()
        enforceBatterySafetyIfNeeded()
    }

    @objc private func toggleAIAutoOff() {
        aiAutoOffEnabled.toggle()
        resetAIAutoOffState()
        savePreferences()
        if aiAutoOffEnabled {
            refreshFromSystem(forcePower: false, forceAI: true)
        }
        updateMenu()
    }

    @objc private func toggleSleepDisplaysOnStart() {
        sleepDisplaysOnStart.toggle()
        savePreferences()
        if sleepDisplaysOnStart, ownsActiveSession {
            displaySleepNotBeforeUptime = ProcessInfo.processInfo.systemUptime + Constants.displayIdleResleepDelay
            lastDisplaySleepActivityUptime = nil
            sleepDisplaysAfterIdleInputIfNeeded()
        } else if !sleepDisplaysOnStart {
            displaySleepNotBeforeUptime = nil
            lastDisplaySleepActivityUptime = nil
            displayController.restoreBrightness()
        }
        updateMenu()
    }

    @objc private func selectTimer(_ sender: NSMenuItem) {
        guard
            let represented = sender.representedObject as? String,
            let choice = TimerChoice.stored(represented)
        else {
            return
        }

        selectedTimer = choice
        savePreferences()
        resetAutoOffTimer()
        updateMenu()
    }

    @objc private func copyRecoveryCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Constants.recoveryCommand, forType: .string)
        showNotification(title: Constants.appName, body: "Recovery command copied.")
    }

    @objc private func toggleLaunchAtLogin() {
        guard #available(macOS 13.0, *) else {
            showAlert(title: "Launch at Login unavailable", message: "This feature requires macOS 13 or later.")
            return
        }

        runAsync {
            let service = SMAppService.mainApp
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } completion: { result in
            if case .failure(let error) = result {
                self.showAlert(title: "Launch at Login failed", message: error.localizedDescription)
                if #available(macOS 13.0, *) {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
            self.updateMenu()
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func setActive(_ enabled: Bool, reason: String?) {
        guard !busy else {
            if !enabled {
                pendingTurnOffReason = reason ?? "Queued turn-off. Clamshell keep-awake will turn off when the current action finishes."
                updateMenu()
            }
            return
        }

        busy = true
        updateMenu()

        runAsync {
            try self.power.setSleepDisabled(enabled)
        } completion: { result in
            self.busy = false
            switch result {
            case .success:
                if enabled {
                    self.observedSleepDisabled = .on
                    self.sessionOwned = true
                    self.savePreferences()
                    self.power.ensureAssertions()
                    self.resetAIAutoOffState()
                    self.resetAutoOffTimer()
                    if let batteryReason = self.batterySafetyTurnOffReason() {
                        self.setActive(false, reason: batteryReason)
                        return
                    }
                    self.refreshFromSystem(forcePower: false, forceAI: true)
                } else {
                    self.observedSleepDisabled = .off
                    self.clearOwnedSessionState(save: true)
                }

                if let pendingReason = self.pendingTurnOffReason {
                    self.pendingTurnOffReason = nil
                    self.setActive(false, reason: pendingReason)
                    return
                }

                let body = reason ?? (enabled ? "Clamshell keep-awake is on." : "Clamshell keep-awake is off.")
                self.showNotification(title: Constants.appName, body: body)
                self.updateMenu()
                self.scheduleStateSync()
                if enabled {
                    self.displaySleepNotBeforeUptime = ProcessInfo.processInfo.systemUptime + Constants.displayIdleResleepDelay
                    self.lastDisplaySleepActivityUptime = nil
                    self.sleepDisplaysAfterIdleInputIfNeeded()
                }
            case .failure(let error):
                self.refreshPrivilegeHelperStatus(force: true)
                self.showAlert(title: enabled ? "Could not turn on" : "Could not turn off", message: error.localizedDescription)
                self.refreshFromSystem(forcePower: true, forceAI: false)
            }
        }
    }

    private func startRefreshTimer() {
        refreshTimer = Timer.scheduledTimer(withTimeInterval: Constants.refreshInterval, repeats: true) { [weak self] _ in
            self?.refreshFromSystem(forcePower: false, forceAI: false)
            self?.sleepDisplaysAfterIdleInputIfNeeded()
        }
    }

    private func scheduleStateSync() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.refreshFromSystem(forcePower: true, forceAI: false)
        }
    }

    private func refreshFromSystem(forcePower: Bool, forceAI: Bool) {
        guard !refreshInFlight else {
            return
        }

        let shouldReadPower = forcePower || sessionOwned || observedSleepDisabled == .on
        let shouldReadAI = shouldCheckAI(force: forceAI)
        guard shouldReadPower || shouldReadAI else {
            return
        }

        refreshInFlight = true
        refreshQueue.async { [weak self] in
            guard let self else { return }

            let powerState = shouldReadPower ? self.power.readSleepDisabled() : nil
            var aiProcessCount: Int?
            var aiProcessCheckFailed = false
            if shouldReadAI {
                do {
                    aiProcessCount = try self.aiProcessReader.runningAIProcesses().count
                } catch {
                    aiProcessCheckFailed = true
                }
            }

            let snapshot = RefreshSnapshot(
                powerState: powerState,
                aiProcessCount: aiProcessCount,
                aiProcessCheckFailed: aiProcessCheckFailed
            )

            DispatchQueue.main.async {
                self.refreshInFlight = false
                self.applyRefreshSnapshot(snapshot)
            }
        }
    }

    private func shouldCheckAI(force: Bool) -> Bool {
        guard ownsActiveSession, aiAutoOffEnabled, !busy else {
            return false
        }

        let now = Date()
        if force || lastAICheckAt == nil {
            lastAICheckAt = now
            return true
        }

        guard let lastAICheckAt else {
            return true
        }

        if now.timeIntervalSince(lastAICheckAt) >= Constants.aiPollInterval {
            self.lastAICheckAt = now
            return true
        }

        return false
    }

    private func applyRefreshSnapshot(_ snapshot: RefreshSnapshot) {
        if let powerState = snapshot.powerState {
            applyObservedPowerState(powerState)
        }

        let aiAction = evaluateAIAutoOff(
            processCount: snapshot.aiProcessCount,
            checkFailed: snapshot.aiProcessCheckFailed
        )

        switch aiAction {
        case .none:
            enforceBatterySafetyIfNeeded()
            updateMenu()
        case .turnOff(let reason):
            setActive(false, reason: reason)
        }
    }

    private func applyObservedPowerState(_ state: PowerState) {
        observedSleepDisabled = state

        switch state {
        case .on:
            if sessionOwned {
                power.ensureAssertions()
                resetAutoOffTimerIfNeeded()
            } else {
                power.releaseAssertions()
                invalidateAutoOffTimer()
                resetAIAutoOffState()
            }
        case .off:
            clearOwnedSessionState(save: true)
        case .unknown:
            break
        }
    }

    private func resetAutoOffTimer() {
        autoOffTimer?.invalidate()
        autoOffTimer = nil
        autoOffDeadline = nil

        guard ownsActiveSession, let interval = selectedTimer.interval else {
            return
        }

        autoOffDeadline = Date().addingTimeInterval(interval)
        autoOffTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            self?.setActive(false, reason: "Timer ended. Clamshell keep-awake is off.")
        }
    }

    private func resetAutoOffTimerIfNeeded() {
        guard autoOffTimer == nil else {
            return
        }

        resetAutoOffTimer()
    }

    private func invalidateAutoOffTimer() {
        autoOffTimer?.invalidate()
        autoOffTimer = nil
        autoOffDeadline = nil
    }

    private func clearOwnedSessionState(save shouldSave: Bool) {
        sessionOwned = false
        invalidateAutoOffTimer()
        resetAIAutoOffState()
        displaySleepNotBeforeUptime = nil
        lastDisplaySleepActivityUptime = nil
        displayController.restoreBrightness()
        power.releaseAssertions()
        if shouldSave {
            savePreferences()
        }
    }

    private func sleepDisplaysAfterIdleInputIfNeeded() {
        guard ownsActiveSession, sleepDisplaysOnStart, !busy else {
            return
        }

        let currentUptime = ProcessInfo.processInfo.systemUptime
        if let notBefore = displaySleepNotBeforeUptime, currentUptime < notBefore {
            return
        }

        guard
            let idleTime = userInputMonitor.idleTime(),
            let lastActivityUptime = userInputMonitor.lastActivityUptime()
        else {
            return
        }

        if idleTime < Constants.displayIdleResleepDelay {
            displayController.restoreBrightness()
            return
        }

        if
            let previous = lastDisplaySleepActivityUptime,
            abs(previous - lastActivityUptime) < Constants.displayActivityTimestampTolerance
        {
            return
        }

        sleepDisplaysNow(lastActivityUptime: lastActivityUptime)
    }

    private func sleepDisplaysNow(lastActivityUptime: TimeInterval? = nil) {
        lastDisplaySleepActivityUptime = lastActivityUptime ?? userInputMonitor.lastActivityUptime()

        DispatchQueue.global(qos: .utility).async {
            self.displayController.sleepDisplaysOrDimFallback()
        }
    }

    private func enforceBatterySafetyIfNeeded() {
        guard let reason = batterySafetyTurnOffReason() else { return }
        setActive(false, reason: reason)
    }

    private func batterySafetyTurnOffReason() -> String? {
        guard ownsActiveSession, batterySafetyEnabled else { return nil }
        let battery = batteryReader.current()
        guard battery.isOnBattery, let percentage = battery.percentage, percentage <= Constants.batteryFloor else {
            return nil
        }

        return "Battery reached \(percentage)%. Clamshell keep-awake is off."
    }

    private func evaluateAIAutoOff(processCount: Int?, checkFailed: Bool) -> AIAutoOffAction {
        guard ownsActiveSession, aiAutoOffEnabled, !busy else {
            return .none
        }

        if checkFailed {
            aiProcessCheckFailed = true
            aiMissingSince = nil
            return .none
        }

        guard let processCount else {
            return .none
        }

        aiProcessCheckFailed = false
        aiLastProcessCount = processCount

        if processCount > 0 {
            aiHasSeenJob = true
            aiMissingSince = nil
            return .none
        }

        guard aiHasSeenJob else {
            aiMissingSince = nil
            return .none
        }

        let now = Date()
        if aiMissingSince == nil {
            aiMissingSince = now
            return .none
        }

        guard let missingSince = aiMissingSince else {
            return .none
        }

        if now.timeIntervalSince(missingSince) >= Constants.aiAutoOffGrace {
            resetAIAutoOffState()
            return .turnOff("AI jobs finished. Clamshell keep-awake is off.")
        }

        return .none
    }

    private func resetAIAutoOffState() {
        aiHasSeenJob = false
        aiMissingSince = nil
        aiLastProcessCount = 0
        aiProcessCheckFailed = false
        lastAICheckAt = nil
    }

    private func aiStatusTitle() -> String {
        guard aiAutoOffEnabled else {
            return "AI: Auto-Off Disabled"
        }

        guard ownsActiveSession else {
            if observedSleepDisabled == .on {
                return "AI: External Session"
            }
            return "AI: Waiting for On"
        }

        if aiProcessCheckFailed {
            return "AI: Check Failed"
        }

        if aiLastProcessCount > 0 {
            return "AI: Running (\(aiLastProcessCount))"
        }

        if aiHasSeenJob, let missingSince = aiMissingSince {
            let remaining = max(0, Constants.aiAutoOffGrace - Date().timeIntervalSince(missingSince))
            let minutes = max(1, Int(ceil(remaining / 60)))
            return "AI: Finishing in \(minutes)m"
        }

        return "AI: Waiting"
    }

    private func autoOffTimeTitle() -> String? {
        guard ownsActiveSession, let autoOffDeadline else {
            return nil
        }

        return timeFormatter.string(from: autoOffDeadline)
    }

    private func statusTitle() -> String {
        switch observedSleepDisabled {
        case .on:
            if sessionOwned, let offTime = autoOffTimeTitle() {
                return "Status: On - Off at \(offTime)"
            }
            return sessionOwned ? "Status: On" : "Status: On (External)"
        case .off:
            return "Status: Off"
        case .unknown:
            return "Status: Checking..."
        }
    }

    private func buttonTitle() -> String {
        switch observedSleepDisabled {
        case .on:
            if sessionOwned, let offTime = autoOffTimeTitle() {
                return "ON \(offTime)"
            }
            return "ON"
        case .off:
            return "OFF"
        case .unknown:
            return "..."
        }
    }

    private func fallbackButtonTitle() -> String {
        switch observedSleepDisabled {
        case .on:
            if sessionOwned, let offTime = autoOffTimeTitle() {
                return "[ON \(offTime)] Clamshell"
            }
            return sessionOwned ? "[ON] Clamshell" : "[EXT] Clamshell"
        case .off:
            return "[OFF] Clamshell"
        case .unknown:
            return "[...] Clamshell"
        }
    }

    private func statusToolTip() -> String {
        switch observedSleepDisabled {
        case .on:
            if sessionOwned, let offTime = autoOffTimeTitle() {
                return "Clamshell keep-awake is on until \(offTime)"
            }
            return sessionOwned ? "Clamshell keep-awake is on" : "SleepDisabled is on outside ClamshellKeeper"
        case .off:
            return "Clamshell keep-awake is off"
        case .unknown:
            return "Checking clamshell keep-awake state"
        }
    }

    private func updateMenu() {
        let battery = batteryReader.current()
        if let menuBarIcon {
            statusItem.button?.image = menuBarIcon
            statusItem.button?.imagePosition = .imageLeading
            statusItem.button?.title = buttonTitle()
        } else {
            statusItem.button?.title = fallbackButtonTitle()
        }
        statusItem.button?.toolTip = statusToolTip()

        statusMenuItem.title = statusTitle()
        batteryMenuItem.title = battery.label
        toggleMenuItem.title = busy ? "Working..." : (isKeepAwakeOn ? "Turn Off" : "Turn On")
        toggleMenuItem.isEnabled = !busy
        toggleMenuItem.state = isKeepAwakeOn ? .on : .off

        setupMenuItem.title = privilegeHelperStatus.menuTitle
        setupMenuItem.isEnabled = !privilegeHelperStatus.isInstalled && !privilegeHelperRefreshInFlight

        timerMenuItem.title = "Timer: \(selectedTimer.title)"
        if let offTime = autoOffTimeTitle() {
            timerMenuItem.title += " (Off at \(offTime))"
        }
        aiAutoOffMenuItem.title = "AI Auto-Off: \(aiAutoOffEnabled ? "On" : "Off")"
        aiAutoOffMenuItem.state = aiAutoOffEnabled ? .on : .off
        aiStatusMenuItem.title = aiStatusTitle()
        sleepDisplaysMenuItem.title = "Sleep Display While On: \(sleepDisplaysOnStart ? "On" : "Off")"
        sleepDisplaysMenuItem.state = sleepDisplaysOnStart ? .on : .off
        batterySafetyMenuItem.title = "Battery Safety: \(batterySafetyEnabled ? "On" : "Off")"
        batterySafetyMenuItem.state = batterySafetyEnabled ? .on : .off

        if #available(macOS 13.0, *) {
            launchAtLoginMenuItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        } else {
            launchAtLoginMenuItem.isEnabled = false
        }

        if let timerMenu = timerMenuItem.submenu {
            for item in timerMenu.items {
                item.state = item.representedObject as? String == selectedTimer.storageValue ? .on : .off
            }
        }
    }

    private func refreshPrivilegeHelperStatus(force: Bool) {
        if privilegeHelperRefreshInFlight {
            return
        }

        if !force, let checkedAt = privilegeHelperStatusCheckedAt {
            let isFresh = Date().timeIntervalSince(checkedAt) < Constants.privilegeHelperStatusTTL
            if isFresh {
                return
            }
        }

        privilegeHelperRefreshInFlight = true
        updateMenu()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let installed = self.power.sudoersRuleInstalled()

            DispatchQueue.main.async {
                self.privilegeHelperRefreshInFlight = false
                self.privilegeHelperStatus = installed ? .installed : .missing
                self.privilegeHelperStatusCheckedAt = Date()
                self.updateMenu()
            }
        }
    }

    private func loadPreferences() {
        let defaults = UserDefaults.standard
        if let storedTimer = defaults.string(forKey: DefaultsKey.selectedTimer), let timer = TimerChoice.stored(storedTimer) {
            selectedTimer = timer
        }

        if defaults.object(forKey: DefaultsKey.batterySafetyEnabled) != nil {
            batterySafetyEnabled = defaults.bool(forKey: DefaultsKey.batterySafetyEnabled)
        }

        if defaults.object(forKey: DefaultsKey.aiAutoOffEnabled) != nil {
            aiAutoOffEnabled = defaults.bool(forKey: DefaultsKey.aiAutoOffEnabled)
        }

        if defaults.object(forKey: DefaultsKey.sleepDisplaysOnStart) != nil {
            sleepDisplaysOnStart = defaults.bool(forKey: DefaultsKey.sleepDisplaysOnStart)
        }

        if defaults.object(forKey: DefaultsKey.sessionOwned) != nil {
            sessionOwned = defaults.bool(forKey: DefaultsKey.sessionOwned)
        }
    }

    private func savePreferences() {
        let defaults = UserDefaults.standard
        defaults.set(selectedTimer.storageValue, forKey: DefaultsKey.selectedTimer)
        defaults.set(batterySafetyEnabled, forKey: DefaultsKey.batterySafetyEnabled)
        defaults.set(aiAutoOffEnabled, forKey: DefaultsKey.aiAutoOffEnabled)
        defaults.set(sleepDisplaysOnStart, forKey: DefaultsKey.sleepDisplaysOnStart)
        defaults.set(sessionOwned, forKey: DefaultsKey.sessionOwned)
    }

    private func runAsync(_ work: @escaping () throws -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<Void, Error>
            do {
                try work()
                result = .success(())
            } catch {
                result = .failure(error)
            }

            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    private func showNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        )
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func showAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.runModal()
    }
}

private let app = NSApplication.shared
private let delegate = AppDelegate()
app.delegate = delegate
app.run()
