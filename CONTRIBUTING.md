# Contributing

Thanks for helping improve ClamshellKeeper.

## First Build

Requirements:

- macOS 13 or newer
- Swift 5.9 or newer
- Xcode Command Line Tools or Xcode

```sh
git clone https://github.com/E0min/ClamshellKeeper.git
cd ClamshellKeeper
swift test
swift build -c release
./Scripts/build-app.sh
```

Expected output:

```text
build/ClamshellKeeper.app
```

## Pull Requests

- Keep PRs small and focused.
- Do not commit `.build/`, `build/`, generated app bundles, zips, credentials, or local machine files.
- Do not broaden the sudoers rule. It must stay limited to:

```text
/usr/bin/pmset -a disablesleep 1
/usr/bin/pmset -a disablesleep 0
```

- Keep automatic Off paths noninteractive. Only the explicit Limited Power Access installer may show an administrator prompt.
- Preserve the lease ordering invariant: confirmed baseline Off, durable `.arming` lease, ready watchdog, `.activating`, suspended process-group identity fsynced before resume, On, `.active`, then verified Off and a `.released` tombstone before guardian cancellation and lease removal.
- Add or update tests for command execution, lease transitions, watchdog policy, timers, and AI process matching.

## Smoke Check

Before opening a PR that touches power behavior:

```sh
swift test
swift build -c release -Xswiftc -strict-concurrency=complete -Xswiftc -warn-concurrency -Xswiftc -warnings-as-errors
./Scripts/build-app.sh
sudo /usr/bin/pmset -a disablesleep 0
pmset -g | grep SleepDisabled
```

`VERSION` is the marketing-version source of truth. The bundle build number comes from Git commit count and the exact commit (including a `-dirty` marker for local changes) is embedded in `Info.plist`.
