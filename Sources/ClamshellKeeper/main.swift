import AppKit
import Foundation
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
    static let visudo = "/usr/sbin/visudo"
    static let batteryFloor = 20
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

    func isSleepDisabled() -> Bool {
        if let ioreg = try? Shell.runChecked("/usr/sbin/ioreg", ["-r", "-k", "SleepDisabled", "-d", "1"]).stdout {
            if ioreg.contains("\"SleepDisabled\" = Yes") {
                return true
            }
            if ioreg.contains("\"SleepDisabled\" = No") {
                return false
            }
        }

        if let pmset = try? Shell.runChecked(Constants.pmset, ["-g"]).stdout {
            return pmset.contains("disablesleep") && pmset.contains("1")
        }

        return false
    }

    func setSleepDisabled(_ enabled: Bool) throws {
        do {
            _ = try Shell.runChecked(Constants.sudo, ["-n", Constants.pmset, "-a", "disablesleep", enabled ? "1" : "0"])
        } catch {
            try runWithAdministratorPrivileges("\(Constants.pmset) -a disablesleep \(enabled ? "1" : "0")")
        }

        try waitForSleepDisabled(enabled)

        if enabled {
            createAssertions()
        } else {
            releaseAssertions()
        }
    }

    func createAssertions() {
        releaseAssertions()

        let reason = "ClamshellKeeper is active" as CFString
        IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &idleAssertion
        )

        IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &systemAssertion
        )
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
        let result = try? Shell.run(Constants.sudo, ["-n", "-l", Constants.pmset, "-a", "disablesleep", "1"])
        return result?.status == 0
    }

    private func waitForSleepDisabled(_ expected: Bool) throws {
        for _ in 0..<20 {
            if isSleepDisabled() == expected {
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

private enum TimerChoice: CaseIterable {
    case oneHour
    case twoHours
    case fourHours
    case untilOff

    var title: String {
        switch self {
        case .oneHour: return "1h"
        case .twoHours: return "2h"
        case .fourHours: return "4h"
        case .untilOff: return "Until Off"
        }
    }

    var interval: TimeInterval? {
        switch self {
        case .oneHour: return 60 * 60
        case .twoHours: return 2 * 60 * 60
        case .fourHours: return 4 * 60 * 60
        case .untilOff: return nil
        }
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let power = PowerController()
    private let batteryReader = BatteryReader()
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

    private var active = false
    private var busy = false
    private var batterySafetyEnabled = true
    private var selectedTimer = TimerChoice.untilOff
    private var autoOffTimer: Timer?
    private var refreshTimer: Timer?

    private let statusMenuItem = NSMenuItem(title: "Status: Checking...", action: nil, keyEquivalent: "")
    private let batteryMenuItem = NSMenuItem(title: "Battery: Checking...", action: nil, keyEquivalent: "")
    private let toggleMenuItem = NSMenuItem(title: "Turn On", action: #selector(toggle), keyEquivalent: "")
    private let setupMenuItem = NSMenuItem(title: "Install Privilege Helper", action: #selector(installPrivileges), keyEquivalent: "")
    private let batterySafetyMenuItem = NSMenuItem(title: "Battery Safety: On", action: #selector(toggleBatterySafety), keyEquivalent: "")
    private let launchAtLoginMenuItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        requestNotificationPermission()
        configureStatusItem()
        buildMenu()
        syncStateFromSystem()
        startRefreshTimer()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if active {
            try? power.setSleepDisabled(false)
        }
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

        toggleMenuItem.target = self
        setupMenuItem.target = self
        batterySafetyMenuItem.target = self
        launchAtLoginMenuItem.target = self

        menu.addItem(statusMenuItem)
        menu.addItem(batteryMenuItem)
        menu.addItem(.separator())
        menu.addItem(toggleMenuItem)

        let timerMenu = NSMenu()
        for choice in TimerChoice.allCases {
            let item = NSMenuItem(title: choice.title, action: #selector(selectTimer(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.title
            timerMenu.addItem(item)
        }
        let timerMenuItem = NSMenuItem(title: "Timer", action: nil, keyEquivalent: "")
        timerMenuItem.submenu = timerMenu
        menu.addItem(timerMenuItem)

        menu.addItem(batterySafetyMenuItem)
        menu.addItem(.separator())
        menu.addItem(setupMenuItem)
        menu.addItem(launchAtLoginMenuItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q"))

        updateMenu()
    }

    @objc private func statusItemClicked() {
        syncStateFromSystem()
    }

    func menuWillOpen(_ menu: NSMenu) {
        syncStateFromSystem()
    }

    @objc private func toggle() {
        setActive(!active, reason: nil)
    }

    @objc private func installPrivileges() {
        runAsync {
            try self.power.installSudoersRule()
        } completion: { result in
            switch result {
            case .success:
                self.showNotification(title: Constants.appName, body: "Privilege helper installed.")
            case .failure(let error):
                self.showAlert(title: "Privilege setup failed", message: error.localizedDescription)
            }
            self.syncStateFromSystem()
        }
    }

    @objc private func toggleBatterySafety() {
        batterySafetyEnabled.toggle()
        updateMenu()
        enforceBatterySafetyIfNeeded()
    }

    @objc private func selectTimer(_ sender: NSMenuItem) {
        guard
            let represented = sender.representedObject as? String,
            let choice = TimerChoice.allCases.first(where: { $0.title == represented })
        else {
            return
        }

        selectedTimer = choice
        resetAutoOffTimer()
        updateMenu()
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
        guard !busy else { return }
        busy = true
        updateMenu()

        runAsync {
            try self.power.setSleepDisabled(enabled)
        } completion: { result in
            self.busy = false
            switch result {
            case .success:
                self.active = enabled
                if enabled {
                    self.resetAutoOffTimer()
                    self.enforceBatterySafetyIfNeeded()
                } else {
                    self.autoOffTimer?.invalidate()
                    self.autoOffTimer = nil
                }
                let body = reason ?? (enabled ? "Clamshell keep-awake is on." : "Clamshell keep-awake is off.")
                self.showNotification(title: Constants.appName, body: body)
                self.updateMenu()
                self.scheduleStateSync()
            case .failure(let error):
                self.showAlert(title: enabled ? "Could not turn on" : "Could not turn off", message: error.localizedDescription)
                self.syncStateFromSystem()
            }
        }
    }

    private func syncStateFromSystem() {
        active = power.isSleepDisabled()
        if active {
            power.createAssertions()
        } else {
            power.releaseAssertions()
        }
        enforceBatterySafetyIfNeeded()
        updateMenu()
    }

    private func startRefreshTimer() {
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.syncStateFromSystem()
        }
    }

    private func scheduleStateSync() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.syncStateFromSystem()
        }
    }

    private func resetAutoOffTimer() {
        autoOffTimer?.invalidate()
        autoOffTimer = nil

        guard active, let interval = selectedTimer.interval else {
            return
        }

        autoOffTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            self?.setActive(false, reason: "Timer ended. Clamshell keep-awake is off.")
        }
    }

    private func enforceBatterySafetyIfNeeded() {
        guard active, batterySafetyEnabled else { return }
        let battery = batteryReader.current()
        guard battery.isOnBattery, let percentage = battery.percentage, percentage <= Constants.batteryFloor else {
            return
        }

        setActive(false, reason: "Battery reached \(percentage)%. Clamshell keep-awake is off.")
    }

    private func updateMenu() {
        let battery = batteryReader.current()
        if let menuBarIcon {
            statusItem.button?.image = menuBarIcon
            statusItem.button?.imagePosition = .imageLeading
            statusItem.button?.title = active ? "ON" : "OFF"
        } else {
            statusItem.button?.title = active ? "[ON] Clamshell" : "[OFF] Clamshell"
        }
        statusItem.button?.toolTip = active ? "Clamshell keep-awake is on" : "Clamshell keep-awake is off"

        statusMenuItem.title = active ? "Status: On" : "Status: Off"
        batteryMenuItem.title = battery.label
        toggleMenuItem.title = busy ? "Working..." : (active ? "Turn Off" : "Turn On")
        toggleMenuItem.isEnabled = !busy
        toggleMenuItem.state = active ? .on : .off

        setupMenuItem.title = power.sudoersRuleInstalled() ? "Privilege Helper: Installed" : "Install Privilege Helper"
        setupMenuItem.isEnabled = !power.sudoersRuleInstalled()

        batterySafetyMenuItem.title = "Battery Safety: \(batterySafetyEnabled ? "On" : "Off")"
        batterySafetyMenuItem.state = batterySafetyEnabled ? .on : .off

        if #available(macOS 13.0, *) {
            launchAtLoginMenuItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        } else {
            launchAtLoginMenuItem.isEnabled = false
        }

        if let timerMenu = menu.item(withTitle: "Timer")?.submenu {
            for item in timerMenu.items {
                item.state = item.title == selectedTimer.title ? .on : .off
            }
        }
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
