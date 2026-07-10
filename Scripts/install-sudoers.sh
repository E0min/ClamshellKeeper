#!/usr/bin/env bash
set -euo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin

USER_NAME="${SUDO_USER:-$(/usr/bin/id -un)}"
TARGET="/private/etc/sudoers.d/clamshellkeeper"

case "$USER_NAME" in
  ''|*[!A-Za-z0-9._-]*)
    echo "Unsupported account name for sudoers: $USER_NAME" >&2
    exit 1
    ;;
esac

/usr/bin/install -d -o root -g wheel -m 0755 /private/etc/sudoers.d
TMP="$(/usr/bin/mktemp /private/etc/sudoers.d/.clamshellkeeper.XXXXXX)"

cleanup() {
  rm -f "$TMP"
}
trap cleanup EXIT

cat > "$TMP" <<EOF
$USER_NAME ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0
EOF

/usr/sbin/chown root:wheel "$TMP"
/bin/chmod 0440 "$TMP"
/usr/sbin/visudo -cf "$TMP"
/bin/mv -f "$TMP" "$TARGET"
/usr/sbin/visudo -c
trap - EXIT
echo "Installed $TARGET"
