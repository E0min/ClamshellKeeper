#!/usr/bin/env bash
set -euo pipefail

USER_NAME="${SUDO_USER:-$(id -un)}"
TARGET="/private/etc/sudoers.d/clamshellkeeper"
TMP="$(mktemp /tmp/clamshellkeeper.XXXXXX)"

cleanup() {
  rm -f "$TMP"
}
trap cleanup EXIT

cat > "$TMP" <<EOF
$USER_NAME ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0
EOF

visudo -cf "$TMP"
install -o root -g wheel -m 0440 "$TMP" "$TARGET"
echo "Installed $TARGET"
