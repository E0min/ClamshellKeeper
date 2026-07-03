# ClamshellKeeper

[English](README.md) | [한국어](README.ko.md)

Cute macOS menu bar app for keeping a MacBook awake in clamshell mode, without hiding the exact `pmset` command it runs.

![ClamshellKeeper app icon](Assets/AppIcon.png)

> Source-build-only preview. No public `.app.zip` is provided until the app is Developer ID signed, notarized, stapled, checksumed, and Gatekeeper-tested.

## What It Does

ClamshellKeeper toggles only these system power commands:

```sh
/usr/bin/pmset -a disablesleep 1
/usr/bin/pmset -a disablesleep 0
```

Admin rights are needed because `pmset -a disablesleep` changes system-wide macOS power settings. The optional sudoers helper grants only those two exact commands, not broad passwordless sudo.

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

## Fast Recovery

If the Mac behaves unexpectedly, feels too warm, or you are unsure whether keep-awake is still active, run:

```sh
sudo /usr/bin/pmset -a disablesleep 0
```

That is the same off command used by the app. You can confirm the state with:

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

- Battery Safety is on by default.
- When keep-awake is active, the app rechecks power state every 30 seconds.
- If the Mac is running on battery and reaches 20%, ClamshellKeeper turns keep-awake off and shows a notification.
- Timers are available for 1h, 2h, 4h, or Until Off, so you can avoid leaving keep-awake enabled indefinitely.
- Quitting the app turns keep-awake off and releases its power assertions.
- The optional sudoers helper stays limited to the two exact `pmset` commands shown above.

ClamshellKeeper does not monitor temperature, control fans, or replace macOS thermal protection. Keep the Mac ventilated, watch for unusual heat, and turn keep-awake off if the machine feels hotter than expected:

```sh
sudo /usr/bin/pmset -a disablesleep 0
```

## Transparency

Relevant implementation paths:

- Power and sudoers flow: [`Sources/ClamshellKeeper/main.swift`](Sources/ClamshellKeeper/main.swift)
- App bundle build: [`Scripts/build-app.sh`](Scripts/build-app.sh)
- Limited sudoers installer: [`Scripts/install-sudoers.sh`](Scripts/install-sudoers.sh)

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
