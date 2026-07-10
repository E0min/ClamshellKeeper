# v0.2.0 (Unreleased)

- Added a durable, private managed-session lease written before global power changes.
- Added a user-space session guardian that owns the serialized On transition and enforces Off on app exit, heartbeat expiry, stalled activation/release, and deadlines.
- Removed interactive authorization from every automatic shutdown path; managed sessions now require the exact limited `NOPASSWD` rule.
- Fixed a subprocess pipe deadlock that could freeze AI polling and battery enforcement on large process tables.
- Added command timeouts and bounded output capture.
- Added generation-tagged power snapshots so stale reads cannot steal ownership from a new session.
- Persisted absolute deadlines for bounded timers in the lease and made normal Quit wait for confirmed Off.
- Removed the brightness-zero display fallback.
- Limited AI process scans to the current user and reduced deterministic desktop-app and text-search false positives.
- Added strict-concurrency-clean builds, 33 core/watchdog regression tests, unique build provenance, and bundled watchdog signing checks.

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
