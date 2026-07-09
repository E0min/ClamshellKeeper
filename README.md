# ClamshellKeeper

[English](README.md) | [한국어](README.ko.md)

macOS menu bar app for people who want to start a long Codex or Claude Code task, close their MacBook, and let the work continue in clamshell mode. It keeps the Mac awake, defaults to a 3h session, and can turn itself off after Codex or Claude Code CLI work appears to finish. It does not run on Windows.

![ClamshellKeeper app icon](Assets/AppIcon.png)

> Source-build-only preview. No public `.app.zip` is provided until the app is Developer ID signed, notarized, stapled, checksumed, and Gatekeeper-tested.

## Why This Exists

Sometimes you hand a long task to Codex or Claude Code, step away, and want to close the laptop. If the MacBook sleeps, terminal work can stop. If you leave sleep disabled indefinitely, battery and heat become the next problem.

ClamshellKeeper puts clamshell keep-awake in the menu bar while keeping the default behavior bounded and reversible.

## What's New

- Turning keep-awake on starts a `3h` timer by default.
- After a Codex or Claude Code CLI process has been seen, keep-awake turns off if those AI processes are gone for 5 minutes.
- Battery safety turns keep-awake off at 20% while on battery power.
- While keep-awake is on, the app asks macOS to sleep the display again after about 1 minute without keyboard, mouse, or trackpad input, so the screen can turn off while work continues.
- The menu bar status shows the scheduled timer-based off time.
- The app distinguishes sessions it turned on from an already-enabled external `SleepDisabled` state.
- The optional helper allows only `pmset -a disablesleep 1` and `pmset -a disablesleep 0`.
- The recovery command can be copied from the menu.

## What It Does

ClamshellKeeper toggles only these system power commands:

```sh
/usr/bin/pmset -a disablesleep 1
/usr/bin/pmset -a disablesleep 0
```

Admin rights are needed because `pmset -a disablesleep` changes system-wide macOS power settings. The optional sudoers helper grants only those two exact commands, not broad passwordless sudo. It does not install a persistent privileged daemon.

## Platform Support

- macOS only.
- Windows and Linux are not supported.
- The app assumes a MacBook clamshell workflow and macOS `pmset` power settings.

## Build From Source

Requirements:

- macOS 13 or newer
- Swift 5.9 or newer
- Xcode Command Line Tools or Xcode

```sh
git clone https://github.com/E0min/ClamshellKeeper.git
cd ClamshellKeeper
./Scripts/build-app.sh
```

The app bundle is created at:

```text
build/ClamshellKeeper.app
```

Install it locally:

```sh
ditto build/ClamshellKeeper.app "$HOME/Applications/ClamshellKeeper.app"
open "$HOME/Applications/ClamshellKeeper.app"
```

If an older copy is already running, quit it from the menu bar and open it again.

## Enable The Limited Helper

From the app menu, choose `Install Privilege Helper`, or run:

```sh
sudo ./Scripts/install-sudoers.sh
```

Verify the helper scope:

```sh
sudo -n -l /usr/bin/pmset -a disablesleep 1
sudo -n -l /usr/bin/pmset -a disablesleep 0
```

Check the current system state:

```sh
pmset -g | grep SleepDisabled
```

## Undo Everything

Turn clamshell keep-awake off:

```sh
sudo /usr/bin/pmset -a disablesleep 0
```

Remove the limited sudoers rule:

```sh
sudo rm -f /private/etc/sudoers.d/clamshellkeeper
```

Remove the app:

```sh
rm -rf "$HOME/Applications/ClamshellKeeper.app"
```

## Safety Defaults

- Turning keep-awake on starts with a 3h timer by default.
- Timers are available for 1h, 2h, 3h, 4h, or Until Off.
- AI Auto-Off is on by default. After ClamshellKeeper sees a Codex or Claude Code CLI process, it turns keep-awake off if those AI processes are gone for 5 minutes.
- AI Auto-Off is process-based. If Codex or Claude Code stays open at an interactive prompt, ClamshellKeeper treats it as still running.
- Sleep Display While On is on by default. The app asks macOS to sleep the display after keep-awake turns on and again after about 1 minute without keyboard, mouse, or trackpad input. If that request fails, it falls back to dimming controllable displays.
- Battery safety is on by default.
- If the Mac is on battery and reaches 20%, ClamshellKeeper turns keep-awake off.
- Timer, battery safety, and AI Auto-Off preferences are saved between launches.
- Quitting the app turns off app-owned keep-awake sessions.
- Recovery command if anything looks wrong:

```sh
sudo /usr/bin/pmset -a disablesleep 0
```

## Transparency

Relevant implementation paths:

- Power and sudoers flow: [`Sources/ClamshellKeeper/main.swift`](Sources/ClamshellKeeper/main.swift)
- App bundle build: [`Scripts/build-app.sh`](Scripts/build-app.sh)
- Limited sudoers installer: [`Scripts/install-sudoers.sh`](Scripts/install-sudoers.sh)

## Limits

- The app does not directly control Wi-Fi or network policy.
- It does not run on Windows.
- `Sleep Display While On` is a display-sleep request. Keyboard, mouse, or trackpad input can wake the display again, and the app requests display sleep again on the next idle cycle.
- AI Auto-Off is process-based. If an AI CLI remains open at a prompt, the app cannot know that the actual task is finished.
- If another app or a manual command enabled `SleepDisabled`, ClamshellKeeper shows it as an external session and does not apply automatic policies.

## How It Compares

This table is intentionally narrow. It covers clamshell keep-awake transparency only.

| Option | Focus | Shows exact system change | Reversible docs | Notes |
| --- | --- | --- | --- | --- |
| ClamshellKeeper | Clamshell keep-awake menu bar toggle | Yes, `pmset -a disablesleep 1/0` | Yes | Source-build-only until signed release is ready |
| Amphetamine | General macOS awake sessions | Not the project focus | App-specific | Mature app, broader feature set |
| KeepingYouAwake | `caffeinate` style awake sessions | Partly | App-specific | Good for idle sleep, not the same as `disablesleep` |
| Lungo | Simple menu bar awake utility | Not the project focus | App-specific | Clean general-purpose awake utility |
| `caffeinate` | CLI idle sleep assertions | Yes | Manual | Does not directly configure `disablesleep` |
| Manual `pmset` | Raw system command | Yes | Manual | Powerful, but easy to forget to undo |

## Release Posture

`v0.1.0` is a source-build preview. Public binary downloads are blocked until:

- Developer ID signing is configured.
- The app is notarized and stapled.
- Gatekeeper validation passes on a clean Mac.
- Release artifacts are produced by protected CI.
- SHA256 checksums are published.

## Contributing

Forks and small fixes are welcome. Start with:

```sh
swift build -c release
./Scripts/build-app.sh
```

See [`CONTRIBUTING.md`](CONTRIBUTING.md) and [`SECURITY.md`](SECURITY.md).
