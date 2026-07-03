# Security

ClamshellKeeper changes system-wide macOS power settings through `pmset`.

## Privileged Scope

The sudoers helper must only allow:

```text
/usr/bin/pmset -a disablesleep 1
/usr/bin/pmset -a disablesleep 0
```

Do not request or merge changes that grant broad passwordless sudo.

## Recovery

If ClamshellKeeper is deleted or crashes while keep-awake is enabled:

```sh
sudo /usr/bin/pmset -a disablesleep 0
sudo rm -f /private/etc/sudoers.d/clamshellkeeper
```

## Reporting

Please open a private security advisory on GitHub if available, or create an issue with minimal reproduction details if the issue is not sensitive.
