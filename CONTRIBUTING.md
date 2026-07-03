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

## Smoke Check

Before opening a PR that touches power behavior:

```sh
swift build -c release
./Scripts/build-app.sh
sudo /usr/bin/pmset -a disablesleep 0
pmset -g | grep SleepDisabled
```
