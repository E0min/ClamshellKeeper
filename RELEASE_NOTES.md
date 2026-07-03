# v0.1.0

Initial source-build-only preview of ClamshellKeeper.

This release intentionally does not attach a zipped `.app` binary. Public binary downloads are blocked until Developer ID signing, notarization, stapling, Gatekeeper validation, protected release CI, and checksums are complete.

Build from source:

```sh
git clone https://github.com/E0min/ClamshellKeeper.git
cd ClamshellKeeper
./Scripts/build-app.sh
```

Recovery:

```sh
sudo /usr/bin/pmset -a disablesleep 0
sudo rm -f /private/etc/sudoers.d/clamshellkeeper
```
